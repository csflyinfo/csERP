package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.storage.StorageService;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/** 业务员客户、拜访、收款和退货图片上传，不复用司机端业务白名单。 */
@RestController
@RequestMapping("/sales/app/upload")
public class SalesAppUploadController {

    private static final Set<String> ALLOWED_BIZ_TYPES = Set.of("CUSTOMER", "VISIT", "RECEIPT", "RETURN");
    private static final long MAX_FILE_SIZE = 5 * 1024 * 1024;

    private final StorageService storageService;
    private final SalesAppContext context;

    public SalesAppUploadController(StorageService storageService, SalesAppContext context) {
        this.storageService = storageService;
        this.context = context;
    }

    @PostMapping("/image")
    public ApiResponse<Map<String, String>> uploadImage(
            @RequestParam("file") MultipartFile file,
            @RequestParam("bizType") String bizType) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        if (file == null || file.isEmpty()) throw new IllegalArgumentException("文件不能为空");
        if (file.getSize() > MAX_FILE_SIZE) throw new IllegalArgumentException("文件大小不能超过 5MB");
        String type = bizType == null ? "" : bizType.trim().toUpperCase();
        if (!ALLOWED_BIZ_TYPES.contains(type)) throw new IllegalArgumentException("不支持的图片类型");
        String contentType = file.getContentType();
        if (contentType == null || !contentType.startsWith("image/")) {
            throw new IllegalArgumentException("仅支持图片文件");
        }

        String extension = extension(file.getOriginalFilename(), contentType);
        String objectKey = "SALES_APP/" + identity.salesmanCode() + "/" + type + "/"
                + LocalDate.now().format(DateTimeFormatter.ISO_LOCAL_DATE) + "/"
                + UUID.randomUUID().toString().replace("-", "") + "." + extension;
        try {
            String url = storageService.upload(file.getBytes(), contentType, objectKey);
            return ApiResponse.ok(Map.of("url", url, "objectKey", objectKey));
        } catch (Exception e) {
            throw new IllegalArgumentException("图片上传失败，请稍后重试", e);
        }
    }

    private static String extension(String filename, String contentType) {
        if (filename != null && filename.contains(".")) {
            String ext = filename.substring(filename.lastIndexOf('.') + 1).toLowerCase();
            if (ext.matches("jpg|jpeg|png|gif|webp")) return ext.equals("jpeg") ? "jpg" : ext;
        }
        return switch (contentType) {
            case "image/png" -> "png";
            case "image/gif" -> "gif";
            case "image/webp" -> "webp";
            default -> "jpg";
        };
    }
}
