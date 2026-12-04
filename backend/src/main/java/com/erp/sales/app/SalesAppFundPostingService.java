package com.erp.sales.app;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.LocalTime;
import java.util.List;
import java.util.Locale;
import java.util.UUID;

/** SALES_APP 受控确认的资金入账；只由收款确认事务调用，不提供独立 HTTP 入口。 */
@Service
public class SalesAppFundPostingService {

    private final JdbcTemplate jdbc;

    public SalesAppFundPostingService(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** 按登记时的资金账户 ID 入账，并按记账日期重建该账户余额链。 */
    @Transactional
    public void postIncome(String fundAccountId, BigDecimal amount, String sourceBill,
                           LocalDate occurredDate, String operator) {
        if (fundAccountId == null || fundAccountId.isBlank()) {
            throw new IllegalArgumentException("收款单缺少资金账户，不能确认到账");
        }
        if (amount == null || amount.signum() <= 0) {
            throw new IllegalArgumentException("入账金额必须大于 0");
        }
        List<FundAccount> rows = jdbc.query("SELECT fund_account_id,fund_account_name,balance "
                        + "FROM base_fund_account WHERE fund_account_id=? FOR UPDATE",
                (rs, rowNum) -> new FundAccount(rs.getString("fund_account_id"),
                        rs.getString("fund_account_name"), rs.getBigDecimal("balance")), fundAccountId);
        if (rows.isEmpty()) throw new IllegalArgumentException("收款资金账户不存在，不能确认到账");
        FundAccount account = rows.get(0);
        BigDecimal opening = nz(account.balance());
        BigDecimal after = opening.add(amount);
        LocalDate date = occurredDate == null ? LocalDate.now() : occurredDate;
        jdbc.update("INSERT INTO fin_fund_ledger(ledger_id,ledger_no,fund_account,direction,amount,"
                        + "source_bill,balance_after,occurred_at,operator_name) VALUES(?,?,?,'IN',?,?,?,?,?)",
                id("FL"), "FUND" + UUID.randomUUID().toString().replace("-", "").toUpperCase(Locale.ROOT),
                account.name(), amount, sourceBill, after,
                Timestamp.valueOf(date.atTime(LocalTime.now())), operator);
        if (jdbc.update("UPDATE base_fund_account SET balance=? WHERE fund_account_id=?",
                after, fundAccountId) != 1) {
            throw new IllegalArgumentException("资金账户余额更新失败，请重试");
        }
        rebuildChain(fundAccountId, account.name());
    }

    private void rebuildChain(String fundAccountId, String fundAccountName) {
        List<FundLedgerRow> rows = jdbc.query("SELECT ledger_id,direction,amount FROM fin_fund_ledger "
                        + "WHERE fund_account=? ORDER BY occurred_at ASC,ledger_no ASC",
                (rs, rowNum) -> new FundLedgerRow(rs.getString("ledger_id"),
                        rs.getString("direction"), rs.getBigDecimal("amount")), fundAccountName);
        if (rows.isEmpty()) return;
        BigDecimal net = BigDecimal.ZERO;
        for (FundLedgerRow row : rows) {
            net = "IN".equals(row.direction()) ? net.add(nz(row.amount())) : net.subtract(nz(row.amount()));
        }
        BigDecimal archive = jdbc.queryForObject(
                "SELECT balance FROM base_fund_account WHERE fund_account_id=?", BigDecimal.class, fundAccountId);
        BigDecimal running = nz(archive).subtract(net);
        for (FundLedgerRow row : rows) {
            running = "IN".equals(row.direction())
                    ? running.add(nz(row.amount())) : running.subtract(nz(row.amount()));
            jdbc.update("UPDATE fin_fund_ledger SET balance_after=? WHERE ledger_id=?", running, row.ledgerId());
        }
        jdbc.update("UPDATE base_fund_account SET balance=? WHERE fund_account_id=?", running, fundAccountId);
    }

    private static BigDecimal nz(BigDecimal value) {
        return value == null ? BigDecimal.ZERO : value;
    }

    private static String id(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "")
                .substring(0, 32 - prefix.length()).toUpperCase(Locale.ROOT);
    }

    private record FundAccount(String id, String name, BigDecimal balance) {}
    private record FundLedgerRow(String ledgerId, String direction, BigDecimal amount) {}
}
