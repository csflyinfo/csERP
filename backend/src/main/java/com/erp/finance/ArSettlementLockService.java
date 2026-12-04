package com.erp.finance;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.util.List;

/**
 * 应收结算中锁：APP 现金与非现金收款登记共用。
 *
 * <p>后台手工结算入口及普通收款 FIFO 必须在事务内调用 {@link #assertNormal(String)}，
 * 用行锁复核最新状态；APP 登记用条件 UPDATE 原子占用。受控财务确认使用
 * {@link #assertOwnedByOrNormal(String, String)}，只放行本收款单持有的锁。
 */
@Service
public class ArSettlementLockService {

    public static final String NORMAL = "NORMAL";
    public static final String SETTLING = "SETTLING";

    private final JdbcTemplate jdbc;

    public ArSettlementLockService(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** 后台手工结算守卫；调用方必须已有事务，FOR UPDATE 才能覆盖后续核销动作。 */
    public void assertNormal(String arNo) {
        List<LockState> rows = jdbc.query("SELECT settle_status, settling_receipt_no "
                        + "FROM fin_ar WHERE ar_no=? FOR UPDATE",
                (rs, rowNum) -> new LockState(rs.getString("settle_status"),
                        rs.getString("settling_receipt_no")), arNo);
        if (!rows.isEmpty()) rejectIfSettling(arNo, rows.get(0));
    }

    /** 受控财务确认可核销本收款单持有的锁，其他收款单占用的锁仍拒绝。 */
    public void assertOwnedByOrNormal(String arNo, String receiptNo) {
        List<LockState> rows = jdbc.query("SELECT settle_status, settling_receipt_no "
                        + "FROM fin_ar WHERE ar_no=? FOR UPDATE",
                (rs, rowNum) -> new LockState(rs.getString("settle_status"),
                        rs.getString("settling_receipt_no")), arNo);
        if (rows.isEmpty()) return;
        LockState state = rows.get(0);
        if (SETTLING.equals(state.status()) && !java.util.Objects.equals(receiptNo, state.receiptNo())) {
            rejectIfSettling(arNo, state);
        }
    }

    /** APP 收款登记原子占用一笔可收应收；失败时优先返回真实占用收款单号。 */
    public void lock(String arNo, String receiptNo) {
        if (arNo == null || arNo.isBlank() || receiptNo == null || receiptNo.isBlank()) {
            throw new IllegalArgumentException("应收单号和收款单号不能为空");
        }
        int updated = jdbc.update("UPDATE fin_ar SET settle_status='SETTLING',settling_receipt_no=? "
                        + "WHERE ar_no=? AND COALESCE(settle_status,'NORMAL')='NORMAL' "
                        + "AND status NOT IN ('VERIFIED','CANCELLED') AND unreceived_amount>0",
                receiptNo, arNo);
        if (updated == 1) return;
        assertNormal(arNo);
        throw new IllegalArgumentException("应收单 " + arNo + " 不存在、已核销或当前不可收款");
    }

    /** 撤销/拒绝/作废时只释放本收款单持有的锁，不能误解锁其他单据。 */
    public int unlockReceipt(String receiptNo) {
        if (receiptNo == null || receiptNo.isBlank()) return 0;
        return jdbc.update("UPDATE fin_ar SET settle_status='NORMAL',settling_receipt_no=NULL "
                + "WHERE settling_receipt_no=? AND settle_status='SETTLING'", receiptNo);
    }

    /** 财务确认时按锁来源反查定向核销范围，不走 FIFO。 */
    public List<String> lockedArNos(String receiptNo) {
        return jdbc.queryForList("SELECT ar_no FROM fin_ar WHERE settle_status='SETTLING' "
                + "AND settling_receipt_no=? ORDER BY ar_no", String.class, receiptNo);
    }

    private static void rejectIfSettling(String arNo, LockState state) {
        if (SETTLING.equals(state.status())) {
            String receipt = state.receiptNo() == null || state.receiptNo().isBlank()
                    ? "未知" : state.receiptNo();
            throw new IllegalArgumentException("应收单 " + arNo + " 正在结算中，占用收款单 "
                    + receipt + "，请等待财务确认或先撤销原收款");
        }
    }

    private record LockState(String status, String receiptNo) {}
}
