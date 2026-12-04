package com.erp.common.security;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;

import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;

class SalesAppGuardInterceptorTest {

    private final SalesAppGuardInterceptor interceptor = new SalesAppGuardInterceptor(new ObjectMapper());

    @AfterEach
    void clearCurrentUser() {
        CurrentUser.clear();
    }

    @Test
    void salesAppTokenIsAccepted() throws Exception {
        CurrentUser.set(CurrentUser.of("U1", "sales01", "业务员", "E1",
                Set.of("SALES_APP_CLERK"), "SALES_APP_CLERK", "SALES_APP", "W1"));
        MockHttpServletResponse response = new MockHttpServletResponse();

        boolean allowed = interceptor.preHandle(new MockHttpServletRequest(), response, new Object());

        assertThat(allowed).isTrue();
        assertThat(response.getStatus()).isEqualTo(200);
    }

    @ParameterizedTest
    @ValueSource(strings = {"ERP", "WMS_PDA", "DRIVER"})
    void otherAppTokensAreRejected(String appType) throws Exception {
        CurrentUser.set(CurrentUser.of("U1", "user", "用户", "E1",
                Set.of("SYS_ADMIN"), "SYS_ADMIN", appType, "W1"));
        MockHttpServletResponse response = new MockHttpServletResponse();

        boolean allowed = interceptor.preHandle(new MockHttpServletRequest(), response, new Object());

        assertThat(allowed).isFalse();
        assertThat(response.getStatus()).isEqualTo(401);
        assertThat(response.getContentAsString()).contains("请使用业务员端重新登录");
    }

    @Test
    void anonymousRequestIsRejected() throws Exception {
        MockHttpServletResponse response = new MockHttpServletResponse();

        boolean allowed = interceptor.preHandle(new MockHttpServletRequest(), response, new Object());

        assertThat(allowed).isFalse();
        assertThat(response.getStatus()).isEqualTo(401);
    }
}
