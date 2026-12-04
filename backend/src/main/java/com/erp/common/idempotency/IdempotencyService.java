package com.erp.common.idempotency;

import com.erp.common.security.CurrentUser;
import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.SerializationFeature;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionSynchronizationManager;
import org.springframework.transaction.support.TransactionTemplate;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.UUID;
import java.util.function.Supplier;

import static org.springframework.transaction.TransactionDefinition.PROPAGATION_REQUIRES_NEW;

/**
 * 移动交易统一幂等执行器（端 + 人员 + 业务类型 + client_request_id 唯一）。
 *
 * <p>调用入口不能已经开启事务。执行器先独立提交 PROCESSING 占位，再在第二个事务中
 * 执行业务动作并把 COMPLETED/首次响应一并提交。业务失败回滚后删除占位，允许修正后
 * 重试；同键不同载荷始终拒绝，同键处理中不重复执行动作。
 */
@Service
public class IdempotencyService {

    private final JdbcTemplate jdbc;
    private final ObjectMapper objectMapper;
    private final ObjectMapper canonicalMapper;
    private final TransactionTemplate requiresNew;

    public IdempotencyService(JdbcTemplate jdbc, ObjectMapper objectMapper,
                              PlatformTransactionManager transactionManager) {
        this.jdbc = jdbc;
        this.objectMapper = objectMapper;
        this.canonicalMapper = objectMapper.copy()
                .configure(SerializationFeature.ORDER_MAP_ENTRIES_BY_KEYS, true);
        this.requiresNew = new TransactionTemplate(transactionManager);
        this.requiresNew.setPropagationBehavior(PROPAGATION_REQUIRES_NEW);
    }

    public Map<String, Object> execute(String bizType, String clientRequestId, Object requestPayload,
                                       Supplier<Map<String, Object>> action) {
        if (TransactionSynchronizationManager.isActualTransactionActive()) {
            throw new IllegalStateException("幂等执行器必须由非事务入口调用");
        }
        Objects.requireNonNull(action, "action");
        CurrentUser.Principal principal = CurrentUser.get();
        if (principal == null || blankToNull(principal.employeeId()) == null) {
            throw new IllegalArgumentException("登录身份缺少人员信息，请重新登录");
        }
        String normalizedBizType = requireText(bizType, "业务类型", 50);
        String normalizedRequestId = requireText(clientRequestId, "clientRequestId", 100);
        String requestHash = sha256(canonicalJson(requestPayload));
        IdemKey key = new IdemKey(principal.appType(), principal.employeeId(),
                normalizedBizType, normalizedRequestId);

        Reservation reservation;
        try {
            reservation = requiresNew.execute(status -> insertReservation(key, requestHash));
        } catch (DuplicateKeyException duplicate) {
            reservation = findReservation(key);
            if (reservation == null) {
                throw new IllegalArgumentException("请求状态已变化，请稍后重试");
            }
        }
        if (!reservation.newlyCreated()) {
            if (!requestHash.equals(reservation.requestHash())) {
                throw new IllegalArgumentException("相同 clientRequestId 的请求内容不一致");
            }
            if ("COMPLETED".equals(reservation.status())) {
                return readResponse(reservation.responseBody());
            }
            throw new IllegalArgumentException("相同请求正在处理，请稍后查询业务结果");
        }

        try {
            return requiresNew.execute(status -> {
                Map<String, Object> response = Objects.requireNonNull(action.get(), "业务动作未返回结果");
                String responseJson = writeJson(response);
                int updated = jdbc.update("""
                        UPDATE sys_idempotency
                        SET status = 'COMPLETED', response_body = ?, completed_at = CURRENT_TIMESTAMP
                        WHERE app_type = ? AND employee_id = ? AND biz_type = ?
                          AND client_request_id = ? AND request_hash = ? AND status = 'PROCESSING'
                        """, responseJson, key.appType(), key.employeeId(), key.bizType(),
                        key.clientRequestId(), requestHash);
                if (updated != 1) {
                    throw new IllegalStateException("幂等占位状态异常，业务结果未提交");
                }
                return response;
            });
        } catch (RuntimeException | Error failure) {
            try {
                requiresNew.executeWithoutResult(status -> jdbc.update("""
                        DELETE FROM sys_idempotency
                        WHERE app_type = ? AND employee_id = ? AND biz_type = ?
                          AND client_request_id = ? AND request_hash = ? AND status = 'PROCESSING'
                        """, key.appType(), key.employeeId(), key.bizType(),
                        key.clientRequestId(), requestHash));
            } catch (RuntimeException cleanupFailure) {
                failure.addSuppressed(cleanupFailure);
            }
            throw failure;
        }
    }

    private Reservation insertReservation(IdemKey key, String requestHash) {
        jdbc.update("""
                INSERT INTO sys_idempotency
                  (id, app_type, employee_id, biz_type, client_request_id, request_hash, status)
                VALUES (?, ?, ?, ?, ?, ?, 'PROCESSING')
                """, UUID.randomUUID().toString().replace("-", ""), key.appType(),
                key.employeeId(), key.bizType(), key.clientRequestId(), requestHash);
        return new Reservation(true, requestHash, "PROCESSING", null);
    }

    private Reservation findReservation(IdemKey key) {
        List<Reservation> rows = jdbc.query("""
                SELECT request_hash, status, response_body
                FROM sys_idempotency
                WHERE app_type = ? AND employee_id = ? AND biz_type = ? AND client_request_id = ?
                """, (rs, rowNum) -> new Reservation(false, rs.getString("request_hash"),
                rs.getString("status"), rs.getString("response_body")),
                key.appType(), key.employeeId(), key.bizType(), key.clientRequestId());
        return rows.isEmpty() ? null : rows.get(0);
    }

    private String canonicalJson(Object value) {
        try {
            return canonicalMapper.writeValueAsString(value);
        } catch (JsonProcessingException e) {
            throw new IllegalArgumentException("请求内容无法序列化", e);
        }
    }

    private String writeJson(Map<String, Object> value) {
        try {
            return objectMapper.writeValueAsString(value);
        } catch (JsonProcessingException e) {
            throw new IllegalStateException("业务响应无法序列化", e);
        }
    }

    private Map<String, Object> readResponse(String responseBody) {
        if (responseBody == null || responseBody.isBlank()) {
            throw new IllegalStateException("幂等记录缺少首次响应");
        }
        try {
            return objectMapper.readValue(responseBody, new TypeReference<>() {});
        } catch (JsonProcessingException e) {
            throw new IllegalStateException("幂等记录中的首次响应无法读取", e);
        }
    }

    private static String requireText(String value, String name, int maxLength) {
        String normalized = blankToNull(value);
        if (normalized == null) throw new IllegalArgumentException(name + " 不能为空");
        if (normalized.length() > maxLength) {
            throw new IllegalArgumentException(name + " 长度不能超过 " + maxLength);
        }
        return normalized;
    }

    private static String blankToNull(String value) {
        if (value == null) return null;
        String trimmed = value.trim();
        return trimmed.isEmpty() ? null : trimmed;
    }

    private static String sha256(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("当前运行环境不支持 SHA-256", e);
        }
    }

    private record IdemKey(String appType, String employeeId, String bizType, String clientRequestId) {}

    private record Reservation(boolean newlyCreated, String requestHash, String status, String responseBody) {}
}
