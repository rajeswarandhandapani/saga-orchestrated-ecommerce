package com.rajeswaran.ecommerce.platform.messaging;

import com.rajeswaran.ecommerce.contracts.Message;
import com.rajeswaran.ecommerce.contracts.MessageTypes;
import org.slf4j.MDC;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;

import java.time.Duration;
import java.util.UUID;

/**
 * Appends a message to the outbox table. MUST be called inside the business transaction
 * (propagation MANDATORY enforces that) so the aggregate change and the message commit or roll back together.
 */
public class OutboxPublisher {

    private final JdbcTemplate jdbc;
    private final MessageCodec codec;

    public OutboxPublisher(JdbcTemplate jdbc, MessageCodec codec) {
        this.jdbc = jdbc;
        this.codec = codec;
    }

    @Transactional(propagation = Propagation.MANDATORY)
    public void append(String topic, Message message) {
        append(topic, message, Duration.ZERO);
    }

    @Transactional(propagation = Propagation.MANDATORY)
    public void append(String topic, Message message, Duration delay) {
        long delayMs = (delay == null || delay.isNegative()) ? 0L : delay.toMillis();
        jdbc.update("""
                        INSERT INTO outbox_message (id, topic, message_key, message_type, payload, correlation_id, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, now() + (? * interval '1 millisecond'))""",
                UUID.randomUUID(), topic, message.orderId().toString(), MessageTypes.nameOf(message),
                codec.encode(message), MDC.get(MessageHeaders.CORRELATION_MDC_KEY), delayMs);
    }

    /** Brings forward pending unpublished outbox rows so lowering the delay takes effect immediately. */
    @Transactional
    public void reschedulePending(Duration maxDelay) {
        long delayMs = (maxDelay == null || maxDelay.isNegative()) ? 0L : maxDelay.toMillis();
        jdbc.update("""
                UPDATE outbox_message
                SET created_at = LEAST(created_at, now() + (? * interval '1 millisecond'))
                WHERE published_at IS NULL""", delayMs);
    }
}
