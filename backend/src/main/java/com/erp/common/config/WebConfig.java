package com.erp.common.config;

import com.erp.common.security.DriverAppGuardInterceptor;
import com.erp.common.security.PdaAppGuardInterceptor;
import com.erp.common.security.RequirePermInterceptor;
import com.erp.common.security.SalesAppGuardInterceptor;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.servlet.config.annotation.CorsRegistry;
import org.springframework.web.servlet.config.annotation.InterceptorRegistry;
import org.springframework.web.servlet.config.annotation.ResourceHandlerRegistry;
import org.springframework.web.servlet.config.annotation.WebMvcConfigurer;

import java.nio.file.Paths;

@Configuration
public class WebConfig implements WebMvcConfigurer {

    private final RequirePermInterceptor requirePermInterceptor;
    private final PdaAppGuardInterceptor pdaAppGuardInterceptor;
    private final DriverAppGuardInterceptor driverAppGuardInterceptor;
    private final SalesAppGuardInterceptor salesAppGuardInterceptor;

    @Value("${storage.type:local}")
    private String storageType;

    @Value("${storage.local.base-dir:./data/uploads}")
    private String localBaseDir;

    @Value("${storage.local.url-prefix:/uploads}")
    private String urlPrefix;

    public WebConfig(RequirePermInterceptor requirePermInterceptor,
                     PdaAppGuardInterceptor pdaAppGuardInterceptor,
                     DriverAppGuardInterceptor driverAppGuardInterceptor,
                     SalesAppGuardInterceptor salesAppGuardInterceptor) {
        this.requirePermInterceptor = requirePermInterceptor;
        this.pdaAppGuardInterceptor = pdaAppGuardInterceptor;
        this.driverAppGuardInterceptor = driverAppGuardInterceptor;
        this.salesAppGuardInterceptor = salesAppGuardInterceptor;
    }

    @Override
    public void addInterceptors(InterceptorRegistry registry) {
        // PRD-28 卡片9：/wms/app/** 端类型隔离（登录端点除外），非 WMS_PDA 令牌一律 401
        registry.addInterceptor(pdaAppGuardInterceptor)
                .addPathPatterns("/wms/app/**")
                .excludePathPatterns(PdaAppGuardInterceptor.LOGIN_PATH);
        // PRD-28 卡片10：/tms/app/** 端类型隔离（登录端点除外），非 DRIVER 令牌一律 401
        registry.addInterceptor(driverAppGuardInterceptor)
                .addPathPatterns("/tms/app/**")
                .excludePathPatterns(
                        DriverAppGuardInterceptor.LOGIN_PATH,
                        // 这两个是【ERP 后台】给司机配置收款账户的管理端点（历史遗留落在 /app 前缀下，
                        // 当前无前端调用方），持 ERP 令牌访问，不能被司机端隔离拦截
                        "/tms/app/settle/driver-accounts/**");
        // PRD-38：/sales/app/** 只接受业务员端令牌；切仓必须重新登录签发新 JWT
        registry.addInterceptor(salesAppGuardInterceptor)
                .addPathPatterns("/sales/app/**")
                .excludePathPatterns(SalesAppGuardInterceptor.LOGIN_PATH);
        // PRD-28：Controller 方法/类上的 @RequirePerm 功能权限校验
        registry.addInterceptor(requirePermInterceptor).addPathPatterns("/**");
    }

    @Override
    public void addCorsMappings(CorsRegistry registry) {
        registry.addMapping("/**")
                .allowedOriginPatterns("*")
                .allowedMethods("GET", "POST", "PUT", "DELETE", "OPTIONS")
                .allowedHeaders("*")
                .allowCredentials(true)
                .maxAge(3600);
    }

    @Override
    public void addResourceHandlers(ResourceHandlerRegistry registry) {
        // 本地存储模式下，将 /uploads/** 映射到文件系统目录
        // （url-prefix 含 /api 前缀供前端访问，resource handler 去掉 /api 因 context-path 已处理）
        if ("local".equals(storageType)) {
            String absPath = Paths.get(localBaseDir).toAbsolutePath().toString().replace("\\", "/");
            registry.addResourceHandler("/uploads/**")
                    .addResourceLocations("file:" + absPath + "/");
        }
    }
}
