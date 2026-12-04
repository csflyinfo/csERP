package com.erp.base;

import com.baomidou.mybatisplus.core.conditions.Wrapper;
import com.baomidou.mybatisplus.core.conditions.update.UpdateWrapper;
import com.erp.base.entity.BaseCustomer;
import com.erp.base.service.BaseBrandService;
import com.erp.base.service.BaseCategoryService;
import com.erp.base.service.BaseCustomerCommandService;
import com.erp.base.service.BaseCustomerService;
import com.erp.base.service.BaseGoodsService;
import com.erp.base.service.BaseSupplierService;
import com.erp.base.service.BaseUnitService;
import com.erp.base.service.BaseWarehouseService;
import com.erp.common.api.ApiResponse;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.system.OperationLogService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class BaseCustomerOwnershipTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private BaseCustomerService customers;
    private BaseController controller;
    private JdbcTemplate jdbc;
    private BaseCustomerCommandService commands;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:base_customer_ownership_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        jdbc = new JdbcTemplate(dataSource);
        jdbc.execute("CREATE TABLE base_employee(employee_code VARCHAR(50), employee_name VARCHAR(100), "
                + "status VARCHAR(20) DEFAULT 'NORMAL', is_salesman BOOLEAN DEFAULT TRUE)");
        jdbc.update("INSERT INTO base_employee(employee_code,employee_name) VALUES('S001','业务员一')");
        customers = mock(BaseCustomerService.class);
        // 客户档案命令服务用真实实现（复用本测试的 jdbc 与 mock 的 customerService）：
        // 唯一姓名解析、部分更新、地址三态等逻辑已下沉到该服务，controller 只做委托。
        commands = new BaseCustomerCommandService(customers, jdbc);
        controller = new BaseController(mock(BaseCategoryService.class), mock(BaseUnitService.class),
                mock(BaseBrandService.class), mock(BaseWarehouseService.class), mock(BaseGoodsService.class),
                customers, mock(BaseSupplierService.class), jdbc, mock(OperationLogService.class),
                mock(DataScopeService.class), mock(FieldMasker.class), mock(GoodsImportSupport.class),
                mock(com.erp.sales.SalesPriceService.class), commands);
    }

    @Test
    void createResolvesUniqueSalesmanCode() {
        ApiResponse<BaseCustomer> result = controller.createCustomer(new HashMap<>(Map.of(
                "customerCode", "C001", "customerName", "客户一", "salesman", "业务员一")));
        assertThat(result.code()).isEqualTo("0");
        assertThat(result.data().getSalesmanCode()).isEqualTo("S001");
        ArgumentCaptor<BaseCustomer> saved = ArgumentCaptor.forClass(BaseCustomer.class);
        verify(customers).save(saved.capture());
        assertThat(saved.getValue().getSalesman()).isEqualTo("业务员一");
        assertThat(saved.getValue().getSalesmanCode()).isEqualTo("S001");
    }

    @Test
    void createRejectsAmbiguousSalesmanName() {
        jdbc.update("INSERT INTO base_employee(employee_code,employee_name) VALUES('S002','业务员一')");
        assertThatThrownBy(() -> controller.createCustomer(new HashMap<>(Map.of(
                "customerCode", "C002", "customerName", "客户二", "salesman", "业务员一"))))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("业务员姓名在人员档案中不唯一，请先按工号核对人员档案");
    }

    @Test
    void importSupportReturnsUniqueActiveSalesmanCode() {
        CustomerImportSupport support = new CustomerImportSupport(jdbc);
        assertThat(support.resolveSalesmanCode("业务员一")).isEqualTo("S001");
        jdbc.update("INSERT INTO base_employee(employee_code,employee_name,status,is_salesman) "
                + "VALUES('S003','停用业务员','DISABLED',TRUE)");
        assertThatThrownBy(() -> support.resolveSalesmanCode("停用业务员"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不存在或非在职业务员");
    }

    @Test
    @SuppressWarnings({"unchecked", "rawtypes"})
    void clearingSalesmanAlsoClearsCodeWithExplicitSetNull() {
        BaseCustomer existing = new BaseCustomer();
        existing.setCustomerId("C1");
        existing.setCustomerCode("C001");
        existing.setCustomerName("客户一");
        existing.setSalesman("业务员一");
        existing.setSalesmanCode("S001");
        when(customers.getOne(any())).thenReturn(existing);

        Map<String, Object> request = new HashMap<>();
        request.put("customerCode", "C001");
        request.put("salesman", "");
        assertThat(controller.updateCustomer(request).code()).isEqualTo("0");

        ArgumentCaptor<Wrapper> wrapper = ArgumentCaptor.forClass(Wrapper.class);
        verify(customers).update(wrapper.capture());
        assertThat(wrapper.getValue()).isInstanceOf(UpdateWrapper.class);
        UpdateWrapper<BaseCustomer> update = (UpdateWrapper<BaseCustomer>) wrapper.getValue();
        assertThat(update.getSqlSet()).contains("salesman").contains("salesman_code");
        assertThat(update.getParamNameValuePairs().values()).hasSize(2).allMatch(v -> v == null);
    }
}
