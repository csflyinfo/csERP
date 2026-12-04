package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.PermissionService;
import com.erp.common.storage.StorageService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.ArSettlementLockService;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.erp.sales.app.SalesAppReceivableService.RegistrationAr;
import com.erp.system.KeyFields;
import com.erp.system.OperationAction;
import com.erp.system.OperationModule;
import com.erp.system.OperationLogService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/** SALES_APP 真实收款登记：只登记、保存快照并锁应收，不审核、不核销、不入资金账。 */
@Service
public class SalesAppReceiptService {

    public static final String SOURCE = "SALES_APP";
    public static final String PENDING_HANDOVER = "PENDING_HANDOVER";
    public static final String PENDING_CONFIRM = "PENDING_CONFIRM";

    private static final Set<String> PAYMENT_METHODS = Set.of("CASH", "WECHAT", "ALIPAY", "BANK");
    private static final Set<String> PAGE_STATUSES = Set.of(
            PENDING_HANDOVER, SalesAppReceiptConfirmationService.HANDOVER_PENDING,
            PENDING_CONFIRM, "RECONCILED", "VOID");
    private static final Map<String, String> MASK_FIELDS = Map.of(
            "amount", "VIEW_FUND_FLOW",
            "allocatedAmount", "VIEW_AR_BALANCE",
            "unreceivedSnapshot", "VIEW_AR_BALANCE");

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final SalesAppCustomerService customers;
    private final SalesAppReceivableService receivables;
    private final ArSettlementLockService settlementLocks;
    private final BillNoGenerator billNos;
    private final StorageService storage;
    private final PermissionService permissions;
    private final FieldMasker fieldMasker;
    private final OperationLogService opLog;

    public SalesAppReceiptService(JdbcTemplate jdbc, SalesAppContext context,
                                  SalesAppCustomerService customers,
                                  SalesAppReceivableService receivables,
                                  ArSettlementLockService settlementLocks,
                                  BillNoGenerator billNos, StorageService storage,
                                  PermissionService permissions, FieldMasker fieldMasker,
                                  OperationLogService opLog) {
        this.jdbc = jdbc;
        this.context = context;
        this.customers = customers;
        this.receivables = receivables;
        this.settlementLocks = settlementLocks;
        this.billNos = billNos;
        this.storage = storage;
        this.permissions = permissions;
        this.fieldMasker = fieldMasker;
        this.opLog = opLog;
    }

    /** 当前业务员可用的收款账户；不返回账户余额。 */
    public List<Map<String, Object>> accounts() {
        SalesIdentity identity = context.requireIdentity();
        return jdbc.query("SELECT f.fund_account_id, f.fund_account_code, f.fund_account_name, "
                        + "f.sales_app_payment_method, f.sales_app_qr_url, f.sales_app_account_name, "
                        + "f.sales_app_account_no, f.sales_app_instruction, f.sales_app_proof_required "
                        + "FROM base_fund_account f "
                        + "JOIN sales_app_employee_fund_account b ON b.fund_account_id=f.fund_account_id "
                        + "AND b.employee_id=? AND b.status='NORMAL' "
                        + "WHERE f.status='NORMAL' AND f.sales_app_enabled=TRUE "
                        + "ORDER BY f.sales_app_sort_order ASC, f.fund_account_code ASC",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("fundAccountId", rs.getString("fund_account_id"));
                    row.put("fundAccountCode", rs.getString("fund_account_code"));
                    row.put("fundAccountName", rs.getString("fund_account_name"));
                    String method = rs.getString("sales_app_payment_method");
                    row.put("paymentMethod", method);
                    row.put("paymentMethodText", paymentMethodText(method));
                    row.put("qrUrl", rs.getString("sales_app_qr_url"));
                    row.put("accountName", rs.getString("sales_app_account_name"));
                    row.put("accountNo", rs.getString("sales_app_account_no"));
                    row.put("instruction", rs.getString("sales_app_instruction"));
                    row.put("proofRequired", rs.getBoolean("sales_app_proof_required"));
                    row.put("cash", "CASH".equals(method));
                    return row;
                }, identity.employeeId());
    }

    @Transactional
    public Map<String, Object> create(Map<String, Object> request) {
        SalesIdentity identity = context.requireIdentity();
        if (!permissions.hasField("VIEW_AR_BALANCE")) {
            throw new IllegalArgumentException("缺少应收金额查看权限，不能登记收款");
        }
        String customerCode = text(request.get("customerCode"));
        if (customerCode.isEmpty()) throw new IllegalArgumentException("客户编码不能为空");
        Map<String, Object> customer = customers.requireOwnedCustomer(customerCode);
        List<AllocationInput> inputs = normalizeAllocations(request.get("allocations"));
        BigDecimal amount = money(request.get("amount"), "收款金额");
        if (amount.signum() <= 0) throw new IllegalArgumentException("收款金额必须大于 0");
        BigDecimal allocationTotal = inputs.stream().map(AllocationInput::amount)
                .reduce(BigDecimal.ZERO, BigDecimal::add);
        if (amount.compareTo(allocationTotal) != 0) {
            throw new IllegalArgumentException("收款金额必须等于各应收分配金额合计");
        }
        Account account = requireAccount(identity, text(request.get("fundAccountId")));
        List<Proof> proofs = normalizeProofs(identity, account.proofRequired(), request.get("proofs"));
        String remark = text(request.get("remark"));
        if (remark.length() > 500) throw new IllegalArgumentException("备注长度不能超过 500 字");

        List<String> arNos = inputs.stream().map(AllocationInput::arNo).toList();
        List<RegistrationAr> lockedRows = receivables.requireOpenForRegistration(identity, customer, arNos);
        Map<String, RegistrationAr> arByNo = new HashMap<>();
        for (RegistrationAr row : lockedRows) arByNo.put(row.arNo(), row);
        String receiptNo = billNos.nextNo("SK", "fin_receipt_bill", "receipt_no");
        for (AllocationInput input : inputs) {
            RegistrationAr ar = arByNo.get(input.arNo());
            if (input.amount().compareTo(ar.unreceivedAmount()) > 0) {
                throw new IllegalArgumentException("应收单 " + input.arNo() + " 的收款金额不能超过未收余额 "
                        + ar.unreceivedAmount().toPlainString() + " 元");
            }
            settlementLocks.lock(input.arNo(), receiptNo);
        }

        String receiptId = id("SK");
        LocalDateTime now = LocalDateTime.now();
        String appStatus = "CASH".equals(account.paymentMethod()) ? PENDING_HANDOVER : PENDING_CONFIRM;
        insertReceipt(receiptId, receiptNo, identity, customer, account, amount,
                appStatus, remark, now, inputs.size() == 1 ? inputs.get(0).arNo() : null);
        jdbc.update("INSERT INTO fin_receipt_detail(detail_id,receipt_id,fund_account,amount,remark,sort_order) "
                        + "VALUES(?,?,?,?,?,1)", id("SKD"), receiptId, account.fundAccountName(), amount,
                paymentMethodText(account.paymentMethod()) + "·待财务处理");
        int sort = 1;
        for (AllocationInput input : inputs) {
            RegistrationAr ar = arByNo.get(input.arNo());
            jdbc.update("INSERT INTO sales_receipt_ar_allocation(allocation_id,receipt_id,receipt_no,ar_id,"
                            + "ar_no,source_bill,allocated_amount,unreceived_snapshot,sort_order) "
                            + "VALUES(?,?,?,?,?,?,?,?,?)", id("SRA"), receiptId, receiptNo, ar.arId(),
                    ar.arNo(), ar.sourceBill(), input.amount(), ar.unreceivedAmount(), sort++);
        }
        sort = 1;
        for (Proof proof : proofs) {
            jdbc.update("INSERT INTO fin_receipt_attachment(attachment_id,receipt_id,receipt_no,file_url,"
                            + "object_key,sort_order) VALUES(?,?,?,?,?,?)", id("SKA"), receiptId,
                    receiptNo, proof.url(), proof.objectKey(), sort++);
        }
        opLog.log(OperationModule.FIN_RECEIPT, OperationAction.CREATE, KeyFields.BIZ_FIN_RECEIPT, receiptId,
                receiptNo, "业务员端登记收款，状态 " + statusText(appStatus) + "，未审核未核销");
        return detail(receiptNo);
    }

    public PageResult<Map<String, Object>> page(PageRequest request) {
        SalesIdentity identity = context.requireIdentity();
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        StringBuilder where = new StringBuilder(" FROM fin_receipt_bill r "
                + "WHERE r.business_source='SALES_APP' AND r.salesman_code=? AND r.warehouse_id=?");
        List<Object> args = new ArrayList<>();
        args.add(identity.salesmanCode());
        args.add(identity.warehouseId());
        String status = text(filters.get("status")).toUpperCase(Locale.ROOT);
        if (!status.isEmpty() && !"ALL".equals(status)) {
            if (!PAGE_STATUSES.contains(status)) throw new IllegalArgumentException("收款单状态不正确");
            where.append(" AND r.sales_app_status=?");
            args.add(status);
        }
        String keyword = text(filters.get("keyword"));
        if (!keyword.isEmpty()) {
            where.append(" AND (LOWER(r.receipt_no) LIKE ? OR LOWER(r.counterparty_name) LIKE ? "
                    + "OR EXISTS (SELECT 1 FROM sales_receipt_ar_allocation a "
                    + "WHERE a.receipt_id=r.receipt_id AND LOWER(a.ar_no) LIKE ?))");
            String like = "%" + keyword.toLowerCase(Locale.ROOT) + "%";
            args.add(like);
            args.add(like);
            args.add(like);
        }
        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(pageSize);
        pageArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> records = jdbc.query("SELECT r.*" + where
                        + " ORDER BY r.create_time DESC, r.receipt_no DESC LIMIT ? OFFSET ?",
                (rs, rowNum) -> mapReceipt(rs), pageArgs.toArray());
        attachListMetadata(records);
        fieldMasker.mask(records, MASK_FIELDS);
        Map<String, Long> counts = statusCounts(identity);
        Map<String, Object> summary = new LinkedHashMap<>();
        summary.put("all", counts.values().stream().mapToLong(Long::longValue).sum());
        summary.putAll(counts);
        return new PageResult<>(records, pageNo, pageSize, total == null ? 0 : total, summary);
    }

    private void attachListMetadata(List<Map<String, Object>> records) {
        if (records.isEmpty()) return;
        List<Object> receiptIds = records.stream().map(row -> row.get("receiptId")).toList();
        String placeholders = String.join(",", Collections.nCopies(receiptIds.size(), "?"));
        Map<String, List<String>> arByReceipt = new HashMap<>();
        jdbc.query("SELECT receipt_id,ar_no FROM sales_receipt_ar_allocation "
                        + "WHERE receipt_id IN (" + placeholders + ") ORDER BY receipt_id,sort_order",
                rs -> {
                    arByReceipt.computeIfAbsent(rs.getString(1), key -> new ArrayList<>())
                            .add(rs.getString(2));
                }, receiptIds.toArray());
        Map<String, Integer> proofCounts = new HashMap<>();
        jdbc.query("SELECT receipt_id,COUNT(*) FROM fin_receipt_attachment "
                        + "WHERE receipt_id IN (" + placeholders + ") GROUP BY receipt_id",
                rs -> {
                    proofCounts.put(rs.getString(1), rs.getInt(2));
                }, receiptIds.toArray());
        for (Map<String, Object> row : records) {
            String receiptId = String.valueOf(row.get("receiptId"));
            row.put("arNos", arByReceipt.getOrDefault(receiptId, List.of()));
            row.put("proofCount", proofCounts.getOrDefault(receiptId, 0));
        }
    }

    public Map<String, Object> detail(String receiptNo) {
        SalesIdentity identity = context.requireIdentity();
        List<Map<String, Object>> rows = jdbc.query("SELECT r.* FROM fin_receipt_bill r "
                        + "WHERE r.receipt_no=? AND r.business_source='SALES_APP' "
                        + "AND r.salesman_code=? AND r.warehouse_id=?",
                (rs, rowNum) -> mapReceipt(rs), receiptNo, identity.salesmanCode(), identity.warehouseId());
        if (rows.isEmpty()) throw new IllegalArgumentException("收款单不存在或无权查看");
        Map<String, Object> receipt = rows.get(0);
        Object receiptId = receipt.get("receiptId");
        receipt.put("allocations", jdbc.query("SELECT ar_no,source_bill,allocated_amount,"
                        + "unreceived_snapshot FROM sales_receipt_ar_allocation "
                        + "WHERE receipt_id=? ORDER BY sort_order", (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("arNo", rs.getString("ar_no"));
                    row.put("sourceBill", rs.getString("source_bill"));
                    row.put("allocatedAmount", rs.getBigDecimal("allocated_amount"));
                    row.put("unreceivedSnapshot", rs.getBigDecimal("unreceived_snapshot"));
                    return row;
                }, receiptId));
        receipt.put("proofs", jdbc.query("SELECT file_url,object_key FROM fin_receipt_attachment "
                + "WHERE receipt_id=? ORDER BY sort_order", (rs, rowNum) -> Map.of(
                "url", rs.getString("file_url"), "objectKey", rs.getString("object_key")), receiptId));
        fieldMasker.mask(receipt, MASK_FIELDS);
        return receipt;
    }

    private Account requireAccount(SalesIdentity identity, String fundAccountId) {
        if (fundAccountId.isEmpty()) throw new IllegalArgumentException("请选择收款账户");
        List<Account> rows = jdbc.query("SELECT f.fund_account_id,f.fund_account_code,f.fund_account_name,"
                        + "f.sales_app_payment_method,f.sales_app_qr_url,f.sales_app_qr_object_key,"
                        + "f.sales_app_account_name,f.sales_app_account_no,f.sales_app_instruction,"
                        + "f.sales_app_proof_required FROM base_fund_account f "
                        + "JOIN sales_app_employee_fund_account b ON b.fund_account_id=f.fund_account_id "
                        + "AND b.employee_id=? AND b.status='NORMAL' "
                        + "WHERE f.fund_account_id=? AND f.status='NORMAL' AND f.sales_app_enabled=TRUE",
                (rs, rowNum) -> new Account(rs.getString("fund_account_id"),
                        rs.getString("fund_account_code"), rs.getString("fund_account_name"),
                        rs.getString("sales_app_payment_method"), rs.getString("sales_app_qr_url"),
                        rs.getString("sales_app_qr_object_key"), rs.getString("sales_app_account_name"),
                        rs.getString("sales_app_account_no"), rs.getString("sales_app_instruction"),
                        rs.getBoolean("sales_app_proof_required")), identity.employeeId(), fundAccountId);
        if (rows.isEmpty()) throw new IllegalArgumentException("收款账户不存在、未启用或未绑定当前业务员");
        Account account = rows.get(0);
        if (!PAYMENT_METHODS.contains(account.paymentMethod())) {
            throw new IllegalArgumentException("收款账户的支付方式配置不正确，请联系管理员");
        }
        return account;
    }

    private void insertReceipt(String receiptId, String receiptNo, SalesIdentity identity,
                               Map<String, Object> customer, Account account, BigDecimal amount,
                               String appStatus, String remark, LocalDateTime now, String sourceArNo) {
        List<String> columns = List.of("receipt_id", "receipt_no", "receipt_date", "status",
                "counterparty_type", "counterparty_code", "counterparty_name", "object_name",
                "fund_account", "amount", "total_amount", "verified_amount", "receipt_type",
                "business_source", "handler", "related_bill_no", "summary", "creator_name", "create_time",
                "salesman", "salesman_code", "sales_app_status", "payment_method", "fund_account_id",
                "fund_account_code", "account_name_snapshot", "account_no_snapshot", "qr_url_snapshot",
                "qr_object_key_snapshot", "payment_instruction_snapshot", "proof_required_snapshot",
                "warehouse_id", "warehouse_name", "source_ar_no");
        List<Object> values = new ArrayList<>();
        Collections.addAll(values, receiptId, receiptNo, java.sql.Date.valueOf(now.toLocalDate()), "PENDING",
                "CUSTOMER", customer.get("customerCode"), customer.get("customerName"),
                customer.get("customerName"), account.fundAccountName(), amount, amount, BigDecimal.ZERO,
                "SETTLE", SOURCE, identity.salesmanName(), "", remark, identity.salesmanName(),
                Timestamp.valueOf(now), identity.salesmanName(), identity.salesmanCode(), appStatus,
                account.paymentMethod(), account.fundAccountId(), account.fundAccountCode(),
                account.accountName(), account.accountNo(), account.qrUrl(), account.qrObjectKey(),
                account.instruction(), account.proofRequired(), identity.warehouseId(),
                identity.warehouseName(), sourceArNo);
        jdbc.update("INSERT INTO fin_receipt_bill(" + String.join(",", columns) + ") VALUES("
                + String.join(",", Collections.nCopies(columns.size(), "?")) + ")", values.toArray());
    }

    private Map<String, Long> statusCounts(SalesIdentity identity) {
        Map<String, Long> result = new LinkedHashMap<>();
        for (String status : PAGE_STATUSES) result.put(status, 0L);
        jdbc.query("SELECT sales_app_status,COUNT(*) AS row_count FROM fin_receipt_bill "
                        + "WHERE business_source='SALES_APP' AND salesman_code=? AND warehouse_id=? "
                        + "GROUP BY sales_app_status", rs -> {
                    String status = rs.getString("sales_app_status");
                    if (status != null) result.put(status, rs.getLong("row_count"));
                }, identity.salesmanCode(), identity.warehouseId());
        return result;
    }

    private static Map<String, Object> mapReceipt(ResultSet rs) throws SQLException {
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("receiptId", rs.getString("receipt_id"));
        row.put("receiptNo", rs.getString("receipt_no"));
        row.put("customerCode", rs.getString("counterparty_code"));
        row.put("customerName", rs.getString("counterparty_name"));
        row.put("fundAccountId", rs.getString("fund_account_id"));
        row.put("fundAccountCode", rs.getString("fund_account_code"));
        row.put("fundAccountName", rs.getString("fund_account"));
        row.put("paymentMethod", rs.getString("payment_method"));
        row.put("paymentMethodText", paymentMethodText(rs.getString("payment_method")));
        row.put("accountName", rs.getString("account_name_snapshot"));
        row.put("accountNo", rs.getString("account_no_snapshot"));
        row.put("qrUrl", rs.getString("qr_url_snapshot"));
        row.put("qrObjectKey", rs.getString("qr_object_key_snapshot"));
        row.put("instruction", rs.getString("payment_instruction_snapshot"));
        row.put("proofRequired", rs.getBoolean("proof_required_snapshot"));
        row.put("amount", rs.getBigDecimal("total_amount"));
        row.put("status", rs.getString("sales_app_status"));
        row.put("statusText", statusText(rs.getString("sales_app_status")));
        row.put("auditStatus", rs.getString("status"));
        row.put("remark", rs.getString("summary"));
        row.put("cancelReason", rs.getString("cancel_reason"));
        row.put("handoverNo", rs.getString("sales_handover_no"));
        Timestamp confirmedAt = rs.getTimestamp("audit_time");
        row.put("confirmedAt", confirmedAt == null ? null : confirmedAt.toLocalDateTime().toString());
        java.sql.Date receiptDate = rs.getDate("receipt_date");
        row.put("receiptDate", receiptDate == null ? null : receiptDate.toLocalDate().toString());
        Timestamp createdAt = rs.getTimestamp("create_time");
        row.put("createdAt", createdAt == null ? null : createdAt.toLocalDateTime().toString());
        row.put("warehouseId", rs.getString("warehouse_id"));
        row.put("warehouseName", rs.getString("warehouse_name"));
        return row;
    }

    private static List<AllocationInput> normalizeAllocations(Object raw) {
        if (!(raw instanceof List<?> list) || list.isEmpty()) {
            throw new IllegalArgumentException("应收分配明细不能为空");
        }
        if (list.size() > 100) throw new IllegalArgumentException("单笔收款最多选择 100 笔应收");
        Map<String, BigDecimal> unique = new LinkedHashMap<>();
        for (Object item : list) {
            if (!(item instanceof Map<?, ?> line)) throw new IllegalArgumentException("应收分配明细格式不正确");
            String arNo = text(line.get("arNo"));
            if (arNo.isEmpty()) throw new IllegalArgumentException("应收单号不能为空");
            if (unique.containsKey(arNo)) throw new IllegalArgumentException("应收单 " + arNo + " 不能重复分配");
            BigDecimal amount = money(line.get("amount"), "应收单 " + arNo + " 的收款金额");
            if (amount.signum() <= 0) throw new IllegalArgumentException("各应收收款金额必须大于 0");
            unique.put(arNo, amount);
        }
        return unique.entrySet().stream().map(e -> new AllocationInput(e.getKey(), e.getValue())).toList();
    }

    private List<Proof> normalizeProofs(SalesIdentity identity, boolean required, Object raw) {
        List<?> list = raw == null ? List.of() : raw instanceof List<?> value ? value : null;
        if (list == null) throw new IllegalArgumentException("收款凭证格式不正确");
        if (required && list.isEmpty()) throw new IllegalArgumentException("当前收款方式必须上传收款凭证");
        if (list.size() > 6) throw new IllegalArgumentException("单笔收款最多上传 6 张凭证");
        String prefix = "SALES_APP/" + identity.salesmanCode() + "/RECEIPT/";
        Set<String> unique = new LinkedHashSet<>();
        List<Proof> result = new ArrayList<>();
        for (Object item : list) {
            if (!(item instanceof Map<?, ?> line)) throw new IllegalArgumentException("收款凭证格式不正确");
            String objectKey = text(line.get("objectKey"));
            String url = text(line.get("url"));
            if (!objectKey.startsWith(prefix) || objectKey.contains("..") || objectKey.length() > 500
                    || url.isEmpty() || url.length() > 500 || !url.endsWith("/" + objectKey)) {
                throw new IllegalArgumentException("收款凭证不属于当前业务员，请重新上传");
            }
            if (!unique.add(objectKey)) throw new IllegalArgumentException("同一收款凭证不能重复添加");
            final byte[] content;
            try {
                content = storage.download(objectKey);
            } catch (RuntimeException ex) {
                throw new IllegalArgumentException("收款凭证不存在或已失效，请重新上传");
            }
            if (content == null || content.length == 0 || content.length > 5 * 1024 * 1024) {
                throw new IllegalArgumentException("收款凭证为空或超过 5MB，请重新上传");
            }
            result.add(new Proof(url, objectKey));
        }
        return result;
    }

    private static BigDecimal money(Object raw, String name) {
        try {
            BigDecimal value = new BigDecimal(text(raw));
            if (value.stripTrailingZeros().scale() > 2) {
                throw new IllegalArgumentException(name + "最多保留 2 位小数");
            }
            return value;
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException(name + "格式不正确");
        }
    }

    static String paymentMethodText(String method) {
        return switch (method == null ? "" : method) {
            case "CASH" -> "现金";
            case "WECHAT" -> "微信";
            case "ALIPAY" -> "支付宝";
            case "BANK" -> "银行卡";
            default -> "未知方式";
        };
    }

    static String statusText(String status) {
        return switch (status == null ? "" : status) {
            case PENDING_HANDOVER -> "已登记·待交账";
            case SalesAppReceiptConfirmationService.HANDOVER_PENDING -> "已交账·待财务确认";
            case PENDING_CONFIRM -> "已登记·待财务确认";
            case "RECONCILED" -> "已核销";
            case "VOID" -> "已作废";
            default -> status == null || status.isBlank() ? "未知状态" : status;
        };
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private static String id(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "")
                .substring(0, 32 - prefix.length()).toUpperCase(Locale.ROOT);
    }

    private record AllocationInput(String arNo, BigDecimal amount) {}
    private record Proof(String url, String objectKey) {}
    private record Account(String fundAccountId, String fundAccountCode, String fundAccountName,
                           String paymentMethod, String qrUrl, String qrObjectKey, String accountName,
                           String accountNo, String instruction, boolean proofRequired) {}
}
