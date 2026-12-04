package com.erp.base;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.RequirePerm;
import com.erp.common.storage.StorageService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

import java.util.Map;
import java.util.UUID;

/** PC 资金账户的 APP 收款二维码上传；对象路径由服务端账户 ID 决定。 */
@RestController
@RequestMapping("/base/master/fund-account")
public class SalesAppFundAccountQrController {

    private static final long MAX_FILE_SIZE = 5 * 1024 * 1024;

    private final JdbcTemplate jdbc;
    private final StorageService storage;

    public SalesAppFundAccountQrController(JdbcTemplate jdbc, StorageService storage) {
        this.jdbc = jdbc;
        this.storage = storage;
    }

    @RequirePerm(value = "base.fund_account.edit", name = "修改")
    @PostMapping("/qr")
    public ApiResponse<Map<String, String>> upload(@RequestParam("fundAccountId") String fundAccountId,
                                                    @RequestParam("file") MultipartFile file) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM base_fund_account WHERE fund_account_id=?",
                Integer.class, fundAccountId);
        if (count == null || count == 0) throw new IllegalArgumentException("资金账户不存在，请先保存账户");
        if (file == null || file.isEmpty()) throw new IllegalArgumentException("二维码图片不能为空");
        if (file.getSize() > MAX_FILE_SIZE) throw new IllegalArgumentException("二维码图片不能超过 5MB");
        String contentType = file.getContentType();
        if (contentType == null || !contentType.startsWith("image/")) {
            throw new IllegalArgumentException("二维码仅支持图片文件");
        }
        String extension = switch (contentType) {
            case "image/png" -> "png";
            case "image/gif" -> "gif";
            case "image/webp" -> "webp";
            case "image/jpeg" -> "jpg";
            default -> throw new IllegalArgumentException("二维码仅支持 JPG、PNG、GIF 或 WebP 图片");
        };
        String objectKey = "SALES_APP_CONFIG/" + fundAccountId + "/"
                + UUID.randomUUID().toString().replace("-", "") + "." + extension;
        try {
            String url = storage.upload(file.getBytes(), contentType, objectKey);
            return ApiResponse.ok(Map.of("url", url, "objectKey", objectKey));
        } catch (Exception e) {
            throw new IllegalArgumentException("二维码上传失败，请稍后重试", e);
        }
    }
}
