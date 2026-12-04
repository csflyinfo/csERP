package com.erp.sales.app;

import com.erp.common.storage.StorageService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockMultipartFile;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class SalesAppUploadControllerTest {

    private StorageService storage;
    private SalesAppUploadController controller;

    @BeforeEach
    void setUp() {
        storage = mock(StorageService.class);
        SalesAppContext context = mock(SalesAppContext.class);
        when(context.requireIdentity()).thenReturn(new SalesAppContext.SalesIdentity(
                "U1", "E1", "E001", "业务员一", "W1", "一仓"));
        controller = new SalesAppUploadController(storage, context);
    }

    @Test
    void uploadsOnlyThroughSalesWhitelistWithTrustedEmployeePath() {
        MockMultipartFile file = new MockMultipartFile(
                "file", "receipt.jpeg", "image/jpeg", new byte[]{1, 2, 3});
        when(storage.upload(any(), eq("image/jpeg"), any())).thenReturn("/uploads/receipt.jpg");

        var response = controller.uploadImage(file, "receipt");

        assertThat(response.code()).isEqualTo("0");
        assertThat(response.data().get("url")).isEqualTo("/uploads/receipt.jpg");
        assertThat(response.data().get("objectKey"))
                .startsWith("SALES_APP/E001/RECEIPT/").endsWith(".jpg");
        verify(storage).upload(any(), eq("image/jpeg"), eq(response.data().get("objectKey")));
    }

    @Test
    void rejectsDriverTypesInvalidFilesAndOversizedImages() {
        MockMultipartFile image = new MockMultipartFile("file", "a.png", "image/png", new byte[]{1});
        assertThatThrownBy(() -> controller.uploadImage(image, "SIGN"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持");
        assertThatThrownBy(() -> controller.uploadImage(
                new MockMultipartFile("file", "a.txt", "text/plain", new byte[]{1}), "VISIT"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("仅支持图片");
        assertThatThrownBy(() -> controller.uploadImage(
                new MockMultipartFile("file", "a.png", "image/png", new byte[5 * 1024 * 1024 + 1]), "RETURN"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("5MB");
        assertThatThrownBy(() -> controller.uploadImage(
                new MockMultipartFile("file", "a.png", "image/png", new byte[0]), "CUSTOMER"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不能为空");
    }
}
