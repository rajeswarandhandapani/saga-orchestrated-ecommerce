package com.rajeswaran.ecommerce.saga.application;

import com.rajeswaran.ecommerce.platform.domain.DomainException;
import com.rajeswaran.ecommerce.platform.messaging.OutboxPublisher;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import java.time.Duration;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Controls the artificial learning/testing delay applied between saga steps.
 * Initialized from startup configuration ({@code saga.delay}, defaulting to 40s) and adjustable at runtime via the UI.
 */
@Service
public class SagaDelaySettings {

    public static final int MAX_DELAY_SECONDS = 300;
    private static final int MAIN_STEPS = 2;

    private static final Logger log = LoggerFactory.getLogger(SagaDelaySettings.class);

    public record DelayConfigView(int delaySeconds, double stepDelaySeconds) {
    }

    private final OutboxPublisher outbox;
    private final AtomicInteger delaySeconds;

    public SagaDelaySettings(OutboxPublisher outbox, @Value("${saga.delay:40s}") Duration initialDelay) {
        this.outbox = outbox;
        long rawSeconds = initialDelay == null ? 40L : initialDelay.toSeconds();
        int clamped = (int) Math.max(0L, Math.min(MAX_DELAY_SECONDS, rawSeconds));
        this.delaySeconds = new AtomicInteger(clamped);
    }

    public DelayConfigView view() {
        int total = delaySeconds.get();
        return new DelayConfigView(total, total / (double) MAIN_STEPS);
    }

    public Duration totalDelay() {
        return Duration.ofSeconds(delaySeconds.get());
    }

    public Duration stepDelay() {
        return Duration.ofMillis(delaySeconds.get() * 1000L / MAIN_STEPS);
    }

    public DelayConfigView updateDelaySeconds(int seconds) {
        if (seconds < 0 || seconds > MAX_DELAY_SECONDS) {
            throw new DomainException("Delay must be between 0 and " + MAX_DELAY_SECONDS + " seconds");
        }
        delaySeconds.set(seconds);
        Duration step = stepDelay();
        outbox.reschedulePending(step);
        log.info("Updated saga simulation delay to {}s ({} ms per step)", seconds, step.toMillis());
        return view();
    }
}
