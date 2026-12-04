package com.erp.base;

import com.erp.base.entity.BaseCustomer;
import com.erp.base.service.BaseCustomerCommandService;
import com.erp.base.service.BaseCustomerCommandService.CustomerUpdateResult;
import com.erp.base.service.BaseCustomerService;
import com.erp.sales.app.FakeCustomerService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/** 客户档案统一命令服务：地址三态、坐标校验、部分变更不透传、变更白名单兜底、拓店建档。 */
class BaseCustomerCommandServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private BaseCustomerCommandService commands;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:cmd_customer_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL')");
        jdbc.update("UPDATE base_price_group SET enabled=TRUE WHERE price_group_code='PG01'");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,contact_name,"
                + "mobile,salesman,salesman_code,status,price_group_code) "
                + "VALUES('C1','C1','客户一','张老板','13800112233','张三','S001','NORMAL','PG01')");
        jdbc.update("INSERT INTO base_customer_address(address_id,customer_code,address_name,"
                + "detail_address,is_default,sort_order,status) "
                + "VALUES('A1','C1','老库房','浦东新区祖冲之路 1 号',1,1,'NORMAL')");
        BaseCustomerService customerService = FakeCustomerService.build(jdbc);
        commands = new BaseCustomerCommandService(customerService, jdbc);
    }

    @Test
    void createCustomerInsertsMainAndAddressesInOneTx() {
        Map<String, Object> request = new HashMap<>();
        request.put("customerCode", "C9");
        request.put("customerName", "新客户");
        request.put("contactName", "王老板");
        request.put("mobile", "13900009999");
        request.put("priceGroupCode", "PG01");
        request.put("salesman", "张三");
        request.put("longitude", "121.5");
        request.put("latitude", "31.2");
        request.put("addresses", List.of(Map.of(
                "addressName", "总店", "detailAddress", "黄浦区南京东路 1 号", "isDefault", true),
                Map.of("addressName", "分店", "detailAddress", "静安区南京西路 2 号", "isDefault", false)));

        BaseCustomer created = commands.createCustomer(request);
        assertThat(created.getCustomerCode()).isEqualTo("C9");
        assertThat(created.getSalesmanCode()).isEqualTo("S001");
        Map<String, Object> row = jdbc.queryForMap(
                "SELECT * FROM base_customer WHERE customer_code = 'C9'");
        assertThat(row.get("STATUS")).isEqualTo("NORMAL");
        assertThat(String.valueOf(row.get("PRICE_GROUP_CODE"))).isEqualTo("PG01");
        List<Map<String, Object>> addrs = jdbc.queryForList(
                "SELECT * FROM base_customer_address WHERE customer_code = 'C9' ORDER BY sort_order");
        assertThat(addrs).hasSize(2);
        assertThat(String.valueOf(addrs.get(0).get("IS_DEFAULT"))).isEqualTo("1");

        // 价格组不存在 → 中文业务错误，整事务回滚
        Map<String, Object> badPriceGroup = new HashMap<>();
        badPriceGroup.put("customerCode", "C10");
        badPriceGroup.put("customerName", "坏价格组");
        badPriceGroup.put("priceGroupCode", "NOPE");
        assertThatThrownBy(() -> commands.createCustomer(badPriceGroup))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("价格组不存在");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM base_customer WHERE customer_code = 'C10'",
                Integer.class)).isZero();
    }

    @Test
    void updateCustomerIsPartialAndAddressesAreThreeState() {
        // 只带 contactName → 名称/价格组/归属不动
        Map<String, Object> request = new HashMap<>();
        request.put("customerCode", "C1");
        request.put("contactName", "陈老板");
        CustomerUpdateResult result = commands.updateCustomer(request);
        assertThat(result.before()).containsEntry("contact_name", "张老板");
        assertThat(result.after()).containsEntry("contact_name", "陈老板");
        Map<String, Object> row = jdbc.queryForMap("SELECT * FROM base_customer WHERE customer_code = 'C1'");
        assertThat(row.get("CUSTOMER_NAME")).isEqualTo("客户一");
        assertThat(row.get("PRICE_GROUP_CODE")).isEqualTo("PG01");
        assertThat(row.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(row.get("STATUS")).isEqualTo("NORMAL");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM base_customer_address WHERE customer_code='C1'",
                Integer.class)).isEqualTo(1); // 地址未提交 → 不变

        // 显式空数组 → 清空地址
        Map<String, Object> clear = new HashMap<>();
        clear.put("customerCode", "C1");
        clear.put("addresses", List.of());
        commands.updateCustomer(clear);
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM base_customer_address WHERE customer_code='C1'",
                Integer.class)).isZero();

        // 非空 → 全量替换
        Map<String, Object> replace = new HashMap<>();
        replace.put("customerCode", "C1");
        replace.put("addresses", List.of(Map.of("detailAddress", "闵行区新地址 3 号", "isDefault", true)));
        commands.updateCustomer(replace);
        List<Map<String, Object>> addrs = jdbc.queryForList(
                "SELECT * FROM base_customer_address WHERE customer_code='C1'");
        assertThat(addrs).hasSize(1);
        assertThat(String.valueOf(addrs.get(0).get("DETAIL_ADDRESS"))).isEqualTo("闵行区新地址 3 号");

        // 非法坐标拒绝，不静默置 null
        Map<String, Object> badGps = new HashMap<>();
        badGps.put("customerCode", "C1");
        badGps.put("longitude", "abc");
        assertThatThrownBy(() -> commands.updateCustomer(badGps))
                .isInstanceOf(IllegalArgumentException.class).hasMessage("经度格式不正确");
        Map<String, Object> outOfRange = new HashMap<>();
        outOfRange.put("customerCode", "C1");
        outOfRange.put("latitude", "95");
        assertThatThrownBy(() -> commands.updateCustomer(outOfRange))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("纬度超出合法范围（-90~90）");
        // 显式空串 = 清空坐标
        Map<String, Object> clearGps = new HashMap<>();
        clearGps.put("customerCode", "C1");
        clearGps.put("longitude", "");
        commands.updateCustomer(clearGps);
        Map<String, Object> afterGps = jdbc.queryForMap(
                "SELECT longitude FROM base_customer WHERE customer_code='C1'");
        assertThat(afterGps.get("LONGITUDE")).isNull();
    }

    @Test
    void updateCustomerClearsOwnershipExplicitlyAndResolvesUniqueName() {
        Map<String, Object> request = new HashMap<>();
        request.put("customerCode", "C1");
        request.put("salesman", "");
        CustomerUpdateResult result = commands.updateCustomer(request);
        Map<String, Object> row = jdbc.queryForMap("SELECT * FROM base_customer WHERE customer_code = 'C1'");
        assertThat(row.get("SALESMAN")).isNull();
        assertThat(row.get("SALESMAN_CODE")).isNull();
        assertThat(result.after().get("salesman")).isEqualTo("");

        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E2','S002','李四','NORMAL')");
        Map<String, Object> assign = new HashMap<>();
        assign.put("customerCode", "C1");
        assign.put("salesman", "李四");
        commands.updateCustomer(assign);
        assertThat(jdbc.queryForObject("SELECT salesman_code FROM base_customer WHERE customer_code='C1'",
                String.class)).isEqualTo("S002");
    }

    @Test
    void applyChangeWritebackRejectsForbiddenAndAppliesWhitelistOnly() {
        Map<String, Object> sneaked = new HashMap<>();
        sneaked.put("customerName", "改名");
        assertThatThrownBy(() -> commands.applyChangeWriteback("C1", sneaked))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("档案变更申请不允许修改字段：customerName");

        Map<String, Object> whitelist = new HashMap<>();
        whitelist.put("contactName", "周老板");
        whitelist.put("mobile", "13988889999");
        whitelist.put("longitude", "121.8");
        whitelist.put("storePhotoUrl", "http://oss/x/photo.jpg");
        whitelist.put("addresses", List.of(Map.of("detailAddress", "虹口区新库房 8 号", "isDefault", true)));
        commands.applyChangeWriteback("C1", whitelist);
        Map<String, Object> row = jdbc.queryForMap("SELECT * FROM base_customer WHERE customer_code='C1'");
        assertThat(row.get("CONTACT_NAME")).isEqualTo("周老板");
        assertThat(row.get("MOBILE")).isEqualTo("13988889999");
        assertThat(String.valueOf(row.get("LONGITUDE"))).isEqualTo("121.8000000");
        assertThat(String.valueOf(row.get("STORE_PHOTO_URL"))).isEqualTo("http://oss/x/photo.jpg");
        assertThat(row.get("CUSTOMER_NAME")).isEqualTo("客户一"); // 名称不被触碰
        assertThat(row.get("STATUS")).isEqualTo("NORMAL"); // 审核期间保持可交易
        List<Map<String, Object>> addrs = jdbc.queryForList(
                "SELECT * FROM base_customer_address WHERE customer_code='C1'");
        assertThat(addrs).hasSize(1);
        assertThat(String.valueOf(addrs.get(0).get("DETAIL_ADDRESS"))).isEqualTo("虹口区新库房 8 号");
    }

    @Test
    void createFromApplyBuildsCustomerWithApplicantOwnershipAndCredit() {
        Map<String, Object> request = new HashMap<>();
        request.put("customerCode", "K000001");
        request.put("customerName", "拓店客户");
        request.put("channelType", "便利店");
        request.put("contactName", "钱老板");
        request.put("mobile", "13700001111");
        request.put("longitude", "121.4");
        request.put("latitude", "31.1");
        request.put("priceGroupCode", "PG01");
        request.put("creditLimit", "3000");
        request.put("salesman", "张三");
        request.put("salesmanCode", "S001");
        request.put("addresses", List.of(Map.of(
                "detailAddress", "浦东新区拓店地址 1 号", "province", "上海市", "isDefault", true)));
        BaseCustomer created = commands.createFromApply(request);
        assertThat(created.getCustomerCode()).isEqualTo("K000001");
        assertThat(created.getSalesmanCode()).isEqualTo("S001");
        Map<String, Object> row = jdbc.queryForMap("SELECT * FROM base_customer WHERE customer_code='K000001'");
        assertThat(new BigDecimal(String.valueOf(row.get("CREDIT_LIMIT")))).isEqualByComparingTo("3000.00");
        assertThat(row.get("STATUS")).isEqualTo("NORMAL");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM base_customer_address "
                + "WHERE customer_code='K000001'", Integer.class)).isEqualTo(1);
    }
}
