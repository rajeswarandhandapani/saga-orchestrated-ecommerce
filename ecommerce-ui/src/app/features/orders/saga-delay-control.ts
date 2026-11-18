import { ChangeDetectionStrategy, Component, DestroyRef, OnInit, inject, signal } from '@angular/core';
import { OrdersApi, SagaDelayConfig } from './orders.api';
import { errorMessage } from '../../shared/errors';

/** Runtime control for the saga orchestrator's learning/testing step delay. */
@Component({
  selector: 'app-saga-delay-control',
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <div class="delay-bar" role="region" aria-label="Saga simulation delay">
      <div class="delay-summary">
        <span class="small muted">Simulation delay:</span>
        @if (config(); as cfg) {
          @if (cfg.delaySeconds === 0) {
            <strong>Off (0s)</strong>
          } @else {
            <strong>{{ cfg.delaySeconds }}s</strong>
            <span class="muted small">({{ cfg.stepDelaySeconds }}s / step)</span>
          }
        } @else {
          <span class="muted small">Loading…</span>
        }
        @if (saved()) {
          <span class="small ok-text" role="status">Updated</span>
        }
      </div>
      <div class="delay-controls">
        @for (preset of presets; track preset) {
          <button
            type="button"
            class="btn small"
            [class.ghost]="config()?.delaySeconds !== preset"
            [disabled]="busy()"
            (click)="apply(preset)"
          >
            {{ preset }}s
          </button>
        }
        <label class="delay-custom">
          <input
            type="number"
            class="qty delay-input"
            min="0"
            max="300"
            step="1"
            aria-label="Custom total delay in seconds"
            [value]="customSeconds()"
            (input)="customSeconds.set($any($event.target).value)"
            (keyup.enter)="applyCustom()"
          />
          <button type="button" class="btn ghost small" [disabled]="busy()" (click)="applyCustom()">Apply</button>
        </label>
      </div>
      @if (error()) {
        <p class="small alert error delay-error">{{ error() }}</p>
      }
    </div>
  `,
})
export class SagaDelayControl implements OnInit {
  private readonly api = inject(OrdersApi);
  readonly presets = [0, 10, 20, 40, 60];
  readonly config = signal<SagaDelayConfig | null>(null);
  readonly customSeconds = signal<string>('40');
  readonly busy = signal(false);
  readonly saved = signal(false);
  readonly error = signal('');
  private savedTimer?: ReturnType<typeof setTimeout>;

  constructor() {
    inject(DestroyRef).onDestroy(() => clearTimeout(this.savedTimer));
  }

  ngOnInit(): void {
    this.api.getDelay().subscribe({
      next: (cfg) => {
        this.config.set(cfg);
        this.customSeconds.set(String(cfg.delaySeconds));
      },
      error: (e) => this.error.set(errorMessage(e)),
    });
  }

  applyCustom(): void {
    const parsed = Math.round(Number(this.customSeconds()));
    if (!Number.isFinite(parsed) || parsed < 0 || parsed > 300) {
      this.error.set('Enter a delay between 0 and 300 seconds.');
      return;
    }
    this.apply(parsed);
  }

  apply(seconds: number): void {
    this.busy.set(true);
    this.error.set('');
    this.saved.set(false);
    this.api.setDelay(seconds).subscribe({
      next: (cfg) => {
        this.config.set(cfg);
        this.customSeconds.set(String(cfg.delaySeconds));
        this.busy.set(false);
        this.saved.set(true);
        clearTimeout(this.savedTimer);
        this.savedTimer = setTimeout(() => this.saved.set(false), 2000);
      },
      error: (e) => {
        this.error.set(errorMessage(e));
        this.busy.set(false);
      },
    });
  }
}
