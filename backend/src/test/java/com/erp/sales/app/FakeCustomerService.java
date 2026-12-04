package com.erp.sales.app;

import com.baomidou.mybatisplus.core.conditions.query.QueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.UpdateWrapper;
import com.erp.base.entity.BaseCustomer;
import com.erp.base.service.BaseCustomerService;
import org.springframework.jdbc.core.JdbcTemplate;

import java.io.Serializable;
import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/**
 * 测试替身：把 MyBatis-Plus 的 {@link BaseCustomerService} 落成真实 H2 行。
 *
 * <p>批三测试不引入 MP 全量配置，只让 {@link BaseCustomerCommandService} 依赖的
 * save / getOne / getById / updateById / update(UpdateWrapper) 五个方法真实读写
 * base_customer 表 —— 归档、审核回写、部分更新（含显式 SET NULL 清空归属）的
 * 数据库结果都可直接断言。</p>
 */
public final class FakeCustomerService {

    private FakeCustomerService() {}

    public static BaseCustomerService build(JdbcTemplate jdbc) {
        BaseCustomerService svc = mock(BaseCustomerService.class);
        when(svc.save(any(BaseCustomer.class))).thenAnswer(inv -> save(jdbc, inv.getArgument(0)));
        when(svc.getOne(any(QueryWrapper.class))).thenAnswer(inv -> find(jdbc, inv.getArgument(0)));
        when(svc.getById(any(Serializable.class))).thenAnswer(inv -> findById(jdbc, inv.getArgument(0)));
        when(svc.updateById(any(BaseCustomer.class))).thenAnswer(inv -> updateById(jdbc, inv.getArgument(0)));
        when(svc.update(any(UpdateWrapper.class))).thenAnswer(inv -> updateWrapper(jdbc, inv.getArgument(0)));
        return svc;
    }

    private static boolean save(JdbcTemplate jdbc, BaseCustomer c) {
        jdbc.update("""
                INSERT INTO base_customer
                (customer_id, customer_code, customer_name, channel_type, contact_name, mobile,
                 longitude, latitude, store_photo_url, price_group_code, credit_limit,
                 salesman, salesman_code, status)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                c.getCustomerId(), c.getCustomerCode(), c.getCustomerName(), c.getChannelType(),
                c.getContactName(), c.getMobile(), c.getLongitude(), c.getLatitude(),
                c.getStorePhotoUrl(), c.getPriceGroupCode(), c.getCreditLimit(),
                c.getSalesman(), c.getSalesmanCode(), c.getStatus());
        return true;
    }

    private static BaseCustomer find(JdbcTemplate jdbc, QueryWrapper<?> wrapper) {
        Object code = firstParamValue(wrapper.getSqlSegment(), wrapper.getParamNameValuePairs());
        if (code == null) return null;
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT customer_id, customer_code, customer_name, channel_type, contact_name, "
                        + "mobile, longitude, latitude, store_photo_url, price_group_code, "
                        + "credit_limit, salesman, salesman_code, status "
                        + "FROM base_customer WHERE customer_code = ?", String.valueOf(code));
        return rows.isEmpty() ? null : toEntity(rows.get(0));
    }

    private static BaseCustomer findById(JdbcTemplate jdbc, Serializable id) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT customer_id, customer_code, customer_name, channel_type, contact_name, "
                        + "mobile, longitude, latitude, store_photo_url, price_group_code, "
                        + "credit_limit, salesman, salesman_code, status "
                        + "FROM base_customer WHERE customer_id = ?", String.valueOf(id));
        return rows.isEmpty() ? null : toEntity(rows.get(0));
    }

    private static BaseCustomer toEntity(Map<String, Object> row) {
        BaseCustomer c = new BaseCustomer();
        c.setCustomerId(str(row, "CUSTOMER_ID"));
        c.setCustomerCode(str(row, "CUSTOMER_CODE"));
        c.setCustomerName(str(row, "CUSTOMER_NAME"));
        c.setChannelType(str(row, "CHANNEL_TYPE"));
        c.setContactName(str(row, "CONTACT_NAME"));
        c.setMobile(str(row, "MOBILE"));
        c.setLongitude(dec(row, "LONGITUDE"));
        c.setLatitude(dec(row, "LATITUDE"));
        c.setStorePhotoUrl(str(row, "STORE_PHOTO_URL"));
        c.setPriceGroupCode(str(row, "PRICE_GROUP_CODE"));
        c.setCreditLimit(dec(row, "CREDIT_LIMIT"));
        c.setSalesman(str(row, "SALESMAN"));
        c.setSalesmanCode(str(row, "SALESMAN_CODE"));
        c.setStatus(str(row, "STATUS"));
        return c;
    }

    private static boolean updateById(JdbcTemplate jdbc, BaseCustomer c) {
        return jdbc.update("""
                UPDATE base_customer SET customer_name = ?, channel_type = ?, contact_name = ?,
                      mobile = ?, longitude = ?, latitude = ?, store_photo_url = ?,
                      price_group_code = ?, credit_limit = ?, salesman = ?, salesman_code = ?,
                      status = ?
                WHERE customer_id = ?
                """,
                c.getCustomerName(), c.getChannelType(), c.getContactName(), c.getMobile(),
                c.getLongitude(), c.getLatitude(), c.getStorePhotoUrl(), c.getPriceGroupCode(),
                c.getCreditLimit(), c.getSalesman(), c.getSalesmanCode(), c.getStatus(),
                c.getCustomerId()) > 0;
    }

    private static boolean updateWrapper(JdbcTemplate jdbc, UpdateWrapper<?> wrapper) {
        Map<String, Object> params = wrapper.getParamNameValuePairs();
        // MP 3.5.x 的 set 片段形如 "salesman=#{ew.paramNameValuePairs.MPGENVAL1},..."
        // （条件参数的键是 MPGENVALn 而非列名，按片段引用取真实值并换成 ? 占位）
        String sqlSet = wrapper.getSqlSet();
        StringBuilder setSql = new StringBuilder();
        List<Object> args = new ArrayList<>();
        java.util.regex.Matcher setMatcher = java.util.regex.Pattern
                .compile("([a-zA-Z0-9_]+)=#\\{ew\\.paramNameValuePairs\\.([A-Za-z0-9]+)\\}")
                .matcher(sqlSet);
        while (setMatcher.find()) {
            if (setSql.length() > 0) setSql.append(", ");
            setSql.append(setMatcher.group(1)).append(" = ?");
            args.add(params.get(setMatcher.group(2)));
        }
        if (setSql.length() == 0) return false;
        Object customerId = firstParamValue(wrapper.getSqlSegment(), params);
        if (customerId == null) return false;
        args.add(customerId);
        return jdbc.update("UPDATE base_customer SET " + setSql + " WHERE customer_id = ?",
                args.toArray()) > 0;
    }

    /** MP 3.5.x 把条件参数放进 paramNameValuePairs（键为 MPGENVALn），从 SQL 片段取回真实参数。 */
    private static Object firstParamValue(String sqlSegment, Map<String, Object> params) {
        if (sqlSegment == null || sqlSegment.isBlank() || params == null || params.isEmpty()) return null;
        java.util.regex.Matcher m = java.util.regex.Pattern
                .compile("paramNameValuePairs\\.([A-Za-z0-9]+)").matcher(sqlSegment);
        return m.find() ? params.get(m.group(1)) : null;
    }

    private static String str(Map<String, Object> row, String key) {
        Object v = row.get(key);
        return v == null ? null : String.valueOf(v);
    }

    private static BigDecimal dec(Map<String, Object> row, String key) {
        Object v = row.get(key);
        if (v == null) return null;
        return v instanceof BigDecimal b ? b : new BigDecimal(String.valueOf(v));
    }
}
