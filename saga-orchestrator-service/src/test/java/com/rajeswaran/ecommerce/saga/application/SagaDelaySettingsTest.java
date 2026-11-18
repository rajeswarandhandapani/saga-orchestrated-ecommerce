package com.rajeswaran.ecommerce.saga.application;

import com.rajeswaran.ecommerce.platform.domain.DomainException;
import com.rajeswaran.ecommerce.platform.messaging.OutboxPublisher;
import org.junit.jupiter.api.Test;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class SagaDelaySettingsTest {

    private static final class RecordingOutboxPublisher extends OutboxPublisher {
        final List<Duration> rescheduled = new ArrayList<>();

        RecordingOutboxPublisher() {
            super(null, null);
        }

        @Override
        public void reschedulePending(Duration maxDelay) {
            rescheduled.add(maxDelay);
        }
    }

    @Test
    void defaultsToFortySecondsSplitAcrossTwoSteps() {
        var outbox = new RecordingOutboxPublisher();
        var settings = new SagaDelaySettings(outbox, Duration.ofSeconds(40));

        assertThat(settings.totalDelay()).isEqualTo(Duration.ofSeconds(40));
        assertThat(settings.stepDelay()).isEqualTo(Duration.ofSeconds(20));
        assertThat(settings.view()).isEqualTo(new SagaDelaySettings.DelayConfigView(40, 20.0));
    }

    @Test
    void clampsInitialStartupDelayWithinAllowedRange() {
        var outbox = new RecordingOutboxPublisher();

        var negative = new SagaDelaySettings(outbox, Duration.ofSeconds(-5));
        assertThat(negative.totalDelay()).isEqualTo(Duration.ZERO);

        var excessive = new SagaDelaySettings(outbox, Duration.ofSeconds(999));
        assertThat(excessive.totalDelay()).isEqualTo(Duration.ofSeconds(SagaDelaySettings.MAX_DELAY_SECONDS));
    }

    @Test
    void updatesRuntimeDelayAndReschedulesPendingOutboxRows() {
        var outbox = new RecordingOutboxPublisher();
        var settings = new SagaDelaySettings(outbox, Duration.ofSeconds(40));

        var updated = settings.updateDelaySeconds(15);

        assertThat(updated).isEqualTo(new SagaDelaySettings.DelayConfigView(15, 7.5));
        assertThat(settings.stepDelay()).isEqualTo(Duration.ofMillis(7500));
        assertThat(outbox.rescheduled).containsExactly(Duration.ofMillis(7500));
    }

    @Test
    void rejectsOutOfRangeUpdates() {
        var outbox = new RecordingOutboxPublisher();
        var settings = new SagaDelaySettings(outbox, Duration.ofSeconds(40));

        assertThatThrownBy(() -> settings.updateDelaySeconds(-1))
                .isInstanceOf(DomainException.class)
                .hasMessageContaining("between 0 and 300");
        assertThatThrownBy(() -> settings.updateDelaySeconds(301))
                .isInstanceOf(DomainException.class)
                .hasMessageContaining("between 0 and 300");
        assertThat(outbox.rescheduled).isEmpty();
    }
}
