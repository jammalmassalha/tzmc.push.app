import { CommonModule } from '@angular/common';
import { Component, OnDestroy, OnInit, inject, signal } from '@angular/core';
import { RouterLink } from '@angular/router';
import { MatButtonModule } from '@angular/material/button';
import { MatCardModule } from '@angular/material/card';
import { MatIconModule } from '@angular/material/icon';
import { Subscription } from 'rxjs';
import { getNotifyBaseUrl, runtimeConfig } from '../../core/config/runtime-config';
import { ChatStoreService } from '../../core/services/chat-store.service';
import { ChatApiService } from '../../core/services/chat-api.service';
import { RealtimeTransportService } from '../../core/services/realtime-transport.service';

interface Summary {
  users: { total: number; approved: number; statusZero: number; registered: number; previousRegistered: number;
    registeredToday?: number; registeredLast7Days?: number; registeredLast30Days?: number };
}
interface Point { day: string; registered: number }
interface HeatmapCell { weekday: number; hour: number; sent: number }
interface Section { available: boolean; counts?: Record<string, number> }
type DetailKind = 'failed-resets' | 'stuck-outbox' | 'workers' | 'user-activity' | 'http-errors' | 'worker-heartbeats';
interface Dashboard {
  summary: Summary;
  registration: Point[];
  sections: Record<string, Section>;
  unmeasured: string[];
  heatmap: HeatmapCell[] | null;
  filters: Record<string, string>;
}

@Component({
  selector: 'app-analytics-dashboard',
  standalone: true,
  imports: [CommonModule, RouterLink, MatButtonModule, MatCardModule, MatIconModule],
  template: `
    @if (allowed()) {
      <main class="dashboard" dir="rtl">
        <header>
          <a mat-button routerLink="/chats"><mat-icon>arrow_forward</mat-icon>חזרה לצ׳אט</a>
          <h1>פעילות ניהולית</h1>
          @if (data(); as snapshot) {
            <button mat-button (click)="exportData(snapshot, false)">CSV</button>
            <button mat-button (click)="exportData(snapshot, true)">JSON</button>
          }
        </header>
        <nav class="filters" aria-label="סינון נתונים">
          @for (item of ranges; track item.value) {
            <button mat-button [class.selected]="range() === item.value" (click)="setRange(item.value)">
              {{ item.label }}
            </button>
          }
          <button mat-button [class.selected]="range() === 'custom'" (click)="setRange('custom')">מותאם</button>
          @if (range() === 'custom') {
            <label>מתאריך <input type="date" [value]="startDate()" (change)="startDate.set($any($event.target).value); clearDetail()"></label>
            <label>עד תאריך <input type="date" [value]="endDate()" (change)="endDate.set($any($event.target).value); clearDetail()"></label>
            <button mat-button (click)="refresh()">החל</button>
          }
          <label>פלטפורמת לקוח
            <select [value]="platform()" (change)="setPlatform($any($event.target).value)">
              <option value="">כל הפלטפורמות</option>
              @for (item of platforms; track item) { <option [value]="item">{{ item }}</option> }
            </select>
          </label>
          <label>מחלקת מוקד
            <input maxlength="64" [value]="departmentDraft()" (input)="departmentDraft.set($any($event.target).value)"
              (keydown.enter)="applyDepartment()">
          </label>
          <button mat-button (click)="applyDepartment()">החל מחלקה</button>
          <button mat-button (click)="live.set(!live())">{{ live() ? 'עדכון חי' : 'מושהה' }}</button>
          <button mat-button (click)="refresh()"><mat-icon>refresh</mat-icon>רענון</button>
        </nav>
        <p>הפלטפורמה מסננת ספירות פלטפורמות וגרסאות; המחלקה מסננת מדדי מוקד בלבד.</p>
        @if (department()) { <p>מחלקה פעילה: {{ department() }}</p> }
        @if (filterError()) { <p role="alert">{{ filterError() }}</p> }
        @if (error()) { <p role="alert">לא ניתן לטעון נתונים. נסו שוב.</p> }
        @if (loading() && !data()) {
          <div class="skeleton-grid" role="status" aria-label="טוען נתונים">
            @for (placeholder of [1, 2, 3, 4]; track placeholder) {
              <div class="skeleton"></div>
            }
          </div>
        }
        @if (data(); as snapshot) {
          <p>נתוני הסטטוס עדכניים; הרישום מוצג לפי ימים ב־UTC.</p>
          @if (snapshot.unmeasured.length) {
            <mat-card appearance="outlined" class="section">
              <mat-card-content>
                <h2>מדדים שאינם נאספים</h2>
                <p>המדדים אינם זמינים; אין פירוש הדבר שערכם אפס.</p>
                <ul>
                  @for (metric of snapshot.unmeasured; track metric) {
                    <li>{{ unmeasuredLabel(metric) }}</li>
                  }
                </ul>
              </mat-card-content>
            </mat-card>
          }
          <section class="grid" aria-label="סקירה כללית">
            @for (card of cards(snapshot.summary.users); track card.label) {
              <mat-card appearance="outlined">
                <mat-card-content>
                  <mat-icon>{{ card.icon }}</mat-icon>
                  <strong>{{ card.value }}</strong>
                  <span>{{ card.label }}</span>
                  @if (card.delta !== undefined) {
                    <small>{{ card.delta >= 0 ? '+' : '' }}{{ card.delta }} לעומת התקופה הקודמת</small>
                  }
                </mat-card-content>
              </mat-card>
            }
          </section>
          <mat-card appearance="outlined" class="section">
            <mat-card-content>
              <h2>רישומים לפי יום</h2>
              @if (snapshot.registration.length) {
                <svg class="registration-chart" dir="ltr" viewBox="0 0 100 100" preserveAspectRatio="none"
                  role="img" aria-label="מגמת רישום" (click)="selectRegistration($event, snapshot.registration)">
                  <path class="registration-area" [attr.d]="registrationArea(snapshot.registration)"></path>
                  <path class="registration-line" [attr.d]="registrationLine(snapshot.registration)"></path>
                  <circle class="registration-point" r="1.5"
                    [attr.cx]="registrationX(snapshot.registration)"
                    [attr.cy]="registrationY(snapshot.registration)"></circle>
                </svg>
                <input type="range" dir="ltr" aria-label="בחירת יום רישום" min="0"
                  [max]="snapshot.registration.length - 1" [value]="registrationIndex(snapshot.registration)"
                  [attr.aria-valuetext]="registrationLabel(snapshot.registration)"
                  (input)="selectedRegistration.set(+$any($event.target).value)">
                <p>{{ registrationLabel(snapshot.registration) }}</p>
              } @else { <p>אין נתוני רישום</p> }
            </mat-card-content>
          </mat-card>
          <mat-card appearance="outlined" class="section">
            <mat-card-content>
              <h2>שעות שיא בהודעות (UTC)</h2>
              @if (snapshot.heatmap; as cells) {
                <div class="heatmap" dir="ltr">
                  <div class="heatmap-row">
                    <span></span>
                    @for (hour of hours; track hour) {
                      <small>{{ hour % 3 === 0 ? hour : '' }}</small>
                    }
                  </div>
                  @for (day of weekdays; track $index; let dayIndex = $index) {
                    <div class="heatmap-row">
                      <small>{{ day }}</small>
                      @for (hour of hours; track hour) {
                        <span class="heatmap-cell" [style.opacity]="heatmapOpacity(cells, dayIndex, hour)"
                          [title]="heatmapLabel(cells, dayIndex, hour)"
                          [attr.aria-label]="heatmapLabel(cells, dayIndex, hour)"></span>
                      }
                    </div>
                  }
                </div>
              } @else { <span>הנתונים אינם זמינים</span> }
            </mat-card-content>
          </mat-card>
          @if (snapshot.sections['passwordReset']; as reset) {
            @if (reset.available) {
              @if (reset.counts; as counts) {
                @if (hasResetStages(counts)) {
                  <mat-card appearance="outlined" class="section">
                    <mat-card-content>
                      <h2>שלבי איפוס</h2>
                      <p>נתונים עדכניים לתקופה שנבחרה, לא שיעורי המרה.</p>
                      @for (stage of resetStages; track stage) {
                        <div class="reset-stage">
                          <span>{{ metricLabel(stage) }}</span>
                          <progress [value]="counts[stage]" [max]="resetTotal(counts)"></progress>
                          <span>{{ counts[stage] }}</span>
                        </div>
                      }
                    </mat-card-content>
                  </mat-card>
                }
              }
            }
          }
          @if (snapshot.sections['messages']; as messages) {
            @if (messages.available) {
              @if (messages.counts; as counts) {
                @if (hasMessageChart(counts)) {
                  <mat-card appearance="outlined" class="section">
                    <mat-card-content>
                      <h2>סטטוס מסירת הודעות</h2>
                      <p>הספירה לפי רשומות הודעה; קטגוריות המסירה עשויות לחפוף.</p>
                      <p>הודעות שנשלחו: {{ counts['sent'] }} · מסירות שנרשמו: {{ counts['delivered'] }}</p>
                      <progress [value]="counts['delivered']" [max]="messageTotal(counts)"></progress>
                      <div class="message-chart" role="img"
                        [attr.aria-label]="'קריאות: ' + counts['read'] + ', לא נקראו: ' + counts['unread']">
                        <span class="read" [style.width.%]="messagePercent(counts, 'read')"></span>
                        <span class="unread" [style.width.%]="messagePercent(counts, 'unread')"></span>
                      </div>
                      <p>קריאות: {{ counts['read'] }} · לא נקראו: {{ counts['unread'] }}</p>
                    </mat-card-content>
                  </mat-card>
                }
              }
            }
          }
          @for (section of sectionNames; track section.key) {
            <mat-card appearance="outlined" class="section">
              <mat-card-content>
                <h2>{{ section.label }}</h2>
                @if (snapshot.sections[section.key]; as details) {
                  @if (details.available) {
                    @if (details.counts && (details.counts | keyvalue).length) {
                      @for (count of details.counts | keyvalue; track count.key) {
                        <span class="count">{{ metricLabel(count.key) }}: {{ count.value }}</span>
                      }
                    } @else { <span>אין נתונים</span> }
                  } @else { <span>הנתונים אינם זמינים</span> }
                }
              </mat-card-content>
            </mat-card>
          }
          <mat-card appearance="outlined" class="section">
            <mat-card-content>
              <h2>פירוט תפעולי</h2>
              <nav aria-label="פירוט תפעולי">
                @for (item of details; track item.kind) {
                  <button mat-button [class.selected]="detailKind() === item.kind" (click)="selectDetail(item.kind)">
                    {{ item.label }}
                  </button>
                }
              </nav>
              @if (detailKind() === 'user-activity') {
                <label>מספר טלפון
                  <input type="tel" [value]="detailUser()" (input)="detailUser.set($any($event.target).value)">
                </label>
                <button mat-button (click)="loadDetail()">חיפוש</button>
              }
              @if (detailLoading()) { <p aria-live="polite">טוען נתונים…</p> }
              @if (detailError()) { <p role="alert">{{ detailError() }}</p> }
              @if (!detailLoading() && detailLoaded() && detailRows().length === 0 && !detailError()) {
                <p>אין נתונים</p>
              }
              @if (detailRows().length) {
                <div class="detail-rows">
                  @for (row of detailRows(); track $index) {
                    <div class="detail-row">
                      @for (field of row | keyvalue; track field.key) {
                        <span><strong>{{ field.key }}</strong>: {{ field.value }}</span>
                      }
                      @if (detailKind() === 'http-errors' && row['CorrelationId']) {
                        <button mat-button (click)="copyCorrelationId(row['CorrelationId'])">העתקת מזהה מעקב</button>
                      }
                    </div>
                  }
                </div>
              }
            </mat-card-content>
          </mat-card>
          <p>נתוני פעילות נוספים אינם זמינים עדיין.</p>
        }
      </main>
    } @else {
      <p role="alert">הגישה נדחתה</p>
    }
  `,
  styles: [`
    .dashboard { max-width: 1200px; margin: auto; padding: 1rem; }
    header { display: flex; align-items: center; gap: .75rem; flex-wrap: wrap; }
    h1 { flex: 1; }
    .filters { position: sticky; top: 0; z-index: 1; background: var(--mat-sys-surface, white);
      display: flex; gap: .25rem; flex-wrap: wrap; padding: .5rem; }
    .selected { border: 1px solid currentColor; border-radius: 2rem; }
    .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: .75rem; }
    .skeleton-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: .75rem; }
    .skeleton { height: 110px; border-radius: .75rem; background: var(--mat-sys-surface-container-highest, #ddd); }
    .grid mat-card-content { display: flex; flex-direction: column; gap: .5rem; padding: 1rem; }
    strong { font-size: 2rem; }
    .section { margin-top: 1rem; }
    .count { display: inline-block; margin: .25rem; padding: .5rem; border: 1px solid #aaa; border-radius: 1rem; }
    .registration-chart { width: 100%; height: 150px; cursor: pointer; }
    .registration-area { fill: var(--mat-sys-primary, #0b57d0); opacity: .18; }
    .registration-line { fill: none; stroke: var(--mat-sys-primary, #0b57d0); stroke-width: 2; vector-effect: non-scaling-stroke; }
    .registration-point { fill: var(--mat-sys-primary, #0b57d0); }
    .heatmap { overflow-x: auto; }
    .heatmap-row { display: grid; grid-template-columns: 3rem repeat(24, 1.4rem); gap: 2px; margin-bottom: 2px; }
    .heatmap-cell { height: 1.4rem; border-radius: 3px; background: var(--mat-sys-primary, #0b57d0); }
    .reset-stage { display: grid; grid-template-columns: minmax(8rem, 1fr) 2fr auto; gap: .5rem; align-items: center; margin-top: .5rem; }
    .reset-stage progress { width: 100%; }
    .message-chart { display: flex; height: .75rem; background: var(--mat-sys-surface-container-highest, #ddd); border-radius: .25rem; overflow: hidden; }
    .message-chart .read { background: var(--mat-sys-primary, #0b57d0); }
    .message-chart .unread { background: var(--mat-sys-tertiary, #7d5260); }
    .detail-rows { max-height: 22rem; overflow: auto; }
    .detail-row { display: flex; flex-wrap: wrap; gap: .75rem; border-bottom: 1px solid var(--mat-sys-outline-variant, #aaa); padding: .5rem 0; }
  `]
})
export class AnalyticsDashboardComponent implements OnInit, OnDestroy {
  private readonly store = inject(ChatStoreService);
  private readonly api = inject(ChatApiService);
  private readonly realtime = inject(RealtimeTransportService);
  readonly range = signal('7d');
  readonly selectedRegistration = signal(0);
  readonly platform = signal('');
  readonly department = signal('');
  readonly departmentDraft = signal('');
  readonly filterError = signal('');
  readonly platforms = ['android', 'ios', 'web', 'windows', 'macos', 'linux', 'fuchsia'];
  readonly startDate = signal(new Date(Date.now() - 6 * 86400000).toISOString().slice(0, 10));
  readonly endDate = signal(new Date().toISOString().slice(0, 10));
  readonly live = signal(true);
  readonly loading = signal(false);
  readonly error = signal(false);
  readonly data = signal<Dashboard | null>(null);
  readonly detailKind = signal<DetailKind | null>(null);
  readonly detailUser = signal('');
  readonly detailRows = signal<Record<string, unknown>[]>([]);
  readonly detailLoading = signal(false);
  readonly detailLoaded = signal(false);
  readonly detailError = signal('');
  readonly ranges = [
    { value: 'today', label: 'היום' },
    { value: '7d', label: '7 ימים' },
    { value: '30d', label: '30 ימים' }
  ];
  readonly sectionNames = [
    { key: 'activity', label: 'פעילות מאז תחילת איסוף הנתונים' },
    { key: 'platforms', label: 'פלטפורמות מדווחות (תיתכן חפיפה בין משתמשים)' },
    { key: 'versions', label: 'גרסאות אפליקציה מדווחות (תיתכן חפיפה בין משתמשים)' },
    { key: 'scanner', label: 'דיווחי סריקה (בחיבור בלבד)' },
    { key: 'uploadScans', label: 'בדיקות העלאה (כולל תמונות ממוזערות)' },
    { key: 'clientOutbox', label: 'תור לקוח (דיווחים עד 10 דקות)' },
    { key: 'pushAttempts', label: 'ניסיונות דחיפה (התקבלו, לא בהכרח נמסרו)' },
    { key: 'workerStream', label: 'זרם עובדים (מצב נוכחי)' },
    { key: 'fcmQueue', label: 'תור FCM (מצב נוכחי)' },
    { key: 'pushClientEvents', label: 'דיווחי דחיפה מהלקוח (בחיבור בלבד)' },
    { key: 'httpHealth', label: 'מצב HTTP (זמני תגובה מקובצים)' },
    { key: 'messageReadLatency', label: 'זמן קריאה להודעות עם אישור' },
    { key: 'messages', label: 'הודעות' },
    { key: 'helpdesk', label: 'מוקד תמיכה' },
    { key: 'helpdeskSla', label: 'SLA מוקד (מדיניות מוגדרת)' },
    { key: 'helpdeskFirstNote', label: 'זמן עד להערה ראשונה מגורם אחר' },
    { key: 'helpdeskResolution', label: 'זמן עד לסטטוס סופי אחרון' },
    { key: 'helpdeskDepartments', label: 'כל הקריאות לפי מחלקה (100 מובילות)' },
    { key: 'passwordReset', label: 'איפוסי סיסמה' },
    { key: 'resetErrors', label: 'כשלי AD לפי קוד שגיאה (100 מובילים)' },
    { key: 'shuttle', label: 'הסעות' },
    { key: 'shuttleBacklog', label: 'תור סנכרון הסעות נוכחי' },
    { key: 'shuttleOperations', label: 'הזמנות תפעול הסעות שנרשמו' },
    { key: 'shuttleOperationsBacklog', label: 'תור תפעול הסעות נוכחי' }
  ];
  readonly weekdays = ['ב׳', 'ג׳', 'ד׳', 'ה׳', 'ו׳', 'ש׳', 'א׳'];
  readonly hours = Array.from({ length: 24 }, (_, hour) => hour);
  readonly resetStages = ['requested', 'birthYearVerified', 'smsVerified', 'encrypted', 'adSuccess'];
  readonly details: Array<{ kind: DetailKind; label: string }> = [
    { kind: 'failed-resets', label: 'איפוסים שנכשלו' },
    { kind: 'stuck-outbox', label: 'תורים תקועים' },
    { kind: 'workers', label: 'עובדים' },
    { kind: 'http-errors', label: 'שגיאות HTTP' },
    { kind: 'worker-heartbeats', label: 'פעימות עובדים' },
    { kind: 'user-activity', label: 'פעילות משתמש' }
  ];
  private timer?: ReturnType<typeof setInterval>;
  private request?: AbortController;
  private detailRequest?: AbortController;
  private analyticsSubscription?: Subscription;

  allowed(): boolean {
    return this.store.isAuthenticated() && this.api.analyticsAccess();
  }

  ngOnInit(): void {
    void this.refresh();
    this.analyticsSubscription = this.realtime.analyticsInvalidation$.subscribe(() => {
      if (this.live() && this.allowed()) void this.refresh();
    });
    this.timer = setInterval(() => { if (this.live()) void this.refresh(); }, 60000);
  }

  ngOnDestroy(): void {
    if (this.timer) clearInterval(this.timer);
    this.request?.abort();
    this.detailRequest?.abort();
    this.analyticsSubscription?.unsubscribe();
  }

  setRange(range: string): void {
    this.clearDetail();
    this.selectedRegistration.set(0);
    this.range.set(range);
    void this.refresh();
  }

  setPlatform(value: string): void {
    if (value && !this.platforms.includes(value)) return;
    if (value !== this.platform()) this.data.set(null);
    this.platform.set(value);
    void this.refresh();
  }

  applyDepartment(): void {
    const value = this.departmentDraft().trim();
    if (value.length > 64 || /[\x00-\x1f\x7f]/.test(value)) {
      this.filterError.set('מחלקה לא תקינה');
      return;
    }
    this.filterError.set('');
    if (value !== this.department()) this.data.set(null);
    this.department.set(value);
    void this.refresh();
  }

  clearDetail(): void {
    this.detailRequest?.abort();
    this.detailKind.set(null);
    this.detailRows.set([]);
    this.detailLoaded.set(false);
    this.detailError.set('');
    this.detailLoading.set(false);
  }

  selectDetail(kind: DetailKind): void {
    this.clearDetail();
    this.detailKind.set(kind);
    if (kind !== 'user-activity') void this.loadDetail();
  }

  async loadDetail(): Promise<void> {
    this.detailRequest?.abort();
    const kind = this.detailKind();
    this.detailRows.set([]);
    this.detailLoaded.set(false);
    this.detailError.set('');
    this.detailLoading.set(false);
    if (!this.allowed() || !kind) return;
    const user = this.detailUser().trim();
    if (kind === 'user-activity' && !/^05\d{8}$/.test(user)) {
      this.detailError.set('מספר טלפון לא תקין');
      return;
    }
    const params = new URLSearchParams();
    if (kind === 'failed-resets' || kind === 'user-activity' || kind === 'http-errors') {
      params.set('range', this.range());
      if (this.range() === 'custom') {
        params.set('start', this.startDate());
        params.set('end', this.endDate());
      }
    }
    if (kind === 'user-activity') params.set('userId', user);
    const controller = new AbortController();
    this.detailRequest = controller;
    this.detailLoading.set(true);
    try {
      const base = `${getNotifyBaseUrl(runtimeConfig.notifyReplyUrl)}/api/admin/dashboard`;
      const query = params.size ? `?${params}` : '';
      const response = await fetch(`${base}/${kind}${query}`, {
        credentials: 'include', signal: controller.signal
      });
      if (!response.ok) throw new Error('Detail request failed');
      const data = await response.json();
      let rows: Record<string, unknown>[];
      let partial = false;
      if (kind === 'workers') {
        rows = Object.entries(data.workers as Record<string, Record<string, unknown>>)
          .map(([worker, status]) => ({ worker, ...status }));
      } else if (kind === 'stuck-outbox') {
        rows = [];
        for (const [source, section] of Object.entries(data.sections as Record<string, { available: boolean; rows?: Record<string, unknown>[] }>)) {
          if (!section.available || !Array.isArray(section.rows)) {
            partial = true;
          } else {
            rows.push(...section.rows.map((row) => ({ source, ...row })));
          }
        }
      } else {
        if (!Array.isArray(data.rows)) throw new Error('Invalid detail response');
        rows = data.rows;
      }
      if (!controller.signal.aborted && this.allowed()) {
        this.detailRows.set(rows);
        this.detailLoaded.set(true);
        if (partial) this.detailError.set('חלק מהנתונים אינם זמינים');
      }
    } catch {
      if (!controller.signal.aborted) this.detailError.set('לא ניתן לטעון נתונים');
    } finally {
      if (!controller.signal.aborted) this.detailLoading.set(false);
    }
  }

  async copyCorrelationId(value: unknown): Promise<void> {
    if (typeof value !== 'string') return;
    try {
      await navigator.clipboard.writeText(value);
    } catch {
      this.detailError.set('לא ניתן להעתיק את מזהה המעקב');
    }
  }

  async refresh(): Promise<void> {
    this.request?.abort();
    if (!this.allowed()) {
      this.data.set(null);
      return;
    }
    if (this.range() === 'custom') {
      const start = Date.parse(`${this.startDate()}T00:00:00Z`);
      const end = Date.parse(`${this.endDate()}T00:00:00Z`);
      if (!Number.isFinite(start) || !Number.isFinite(end) || end < start || end - start >= 366 * 86400000) {
        this.error.set(true);
        this.loading.set(false);
        this.data.set(null);
        return;
      }
    }
    const controller = new AbortController();
    this.request = controller;
    this.loading.set(true);
    this.error.set(false);
    const base = `${getNotifyBaseUrl(runtimeConfig.notifyReplyUrl)}/api/admin/dashboard`;
    const params = new URLSearchParams({ range: this.range() });
    if (this.range() === 'custom') {
      params.set('start', this.startDate());
      params.set('end', this.endDate());
    }
    const query = `?${params}`;
    const breakdownParams = new URLSearchParams(params);
    if (this.platform()) breakdownParams.set('platform', this.platform());
    if (this.department()) breakdownParams.set('department', this.department());
    try {
      const heatmapRequest = fetch(`${base}/message-heatmap${query}`, {
        credentials: 'include', signal: controller.signal
      }).catch(() => null);
      const responses = await Promise.all(['summary', 'timeseries', 'breakdowns'].map((endpoint) =>
        fetch(`${base}/${endpoint}${endpoint === 'breakdowns' ? `?${breakdownParams}` : query}`, { credentials: 'include', signal: controller.signal })
      ));
      if (responses.some((response) => !response.ok)) throw new Error('Dashboard request failed');
      const [summary, timeseries, breakdowns] = await Promise.all(responses.map((response) => response.json()));
      const heatmapResponse = await heatmapRequest;
      let heatmap: HeatmapCell[] | null = null;
      if (heatmapResponse?.ok) {
        const body = await heatmapResponse.json().catch(() => null);
        if (body?.timezone === 'UTC' && Array.isArray(body.cells) && body.cells.length === 168 &&
            body.cells.every((cell: HeatmapCell, index: number) =>
              cell.weekday === Math.floor(index / 24) && cell.hour === index % 24 &&
              Number.isInteger(cell.sent) && cell.sent >= 0)) {
          heatmap = body.cells;
        }
      }
      if (this.allowed() && !controller.signal.aborted) {
        this.data.set({ summary, registration: timeseries.registration, sections: breakdowns.sections, heatmap,
          unmeasured: Array.isArray(breakdowns.unmeasured) ? breakdowns.unmeasured.filter((value: unknown): value is string => typeof value === 'string') : [],
          filters: Object.fromEntries(breakdownParams.entries()) });
      }
    } catch (error) {
      if (!controller.signal.aborted) {
        this.data.set(null);
        this.error.set(true);
      }
    } finally {
      if (!controller.signal.aborted) this.loading.set(false);
    }
  }

  cards(users: Summary['users']): Array<{ label: string; value: number; icon: string; delta?: number }> {
    return [
      { label: 'כלל הרשומים', value: users.total, icon: 'people' },
      { label: 'סטטוס מאושר', value: users.approved, icon: 'verified_user' },
      { label: 'סטטוס 0 ללא חריג', value: users.statusZero, icon: 'person' },
      { label: 'נרשמו בתקופה', value: users.registered, icon: 'person_add',
        delta: users.registered - users.previousRegistered },
      ...(users.registeredToday === undefined ? [] : [{ label: 'נרשמו היום (UTC)', value: users.registeredToday, icon: 'today' }]),
      ...(users.registeredLast7Days === undefined ? [] : [{ label: 'נרשמו ב־7 ימים (UTC)', value: users.registeredLast7Days, icon: 'date_range' }]),
      ...(users.registeredLast30Days === undefined ? [] : [{ label: 'נרשמו ב־30 ימים (UTC)', value: users.registeredLast30Days, icon: 'calendar_month' }])
    ];
  }

  registrationIndex(points: Point[]): number {
    return Math.min(Math.max(0, this.selectedRegistration()), points.length - 1);
  }

  registrationLabel(points: Point[]): string {
    const point = points[this.registrationIndex(points)];
    return point ? `${point.day}: ${point.registered}` : '';
  }

  registrationX(points: Point[]): number {
    return points.length === 1 ? 50 : this.registrationIndex(points) * 100 / (points.length - 1);
  }

  registrationY(points: Point[]): number {
    const max = Math.max(1, ...points.map((point) => point.registered));
    return 100 - points[this.registrationIndex(points)].registered * 96 / max;
  }

  registrationLine(points: Point[]): string {
    const max = Math.max(1, ...points.map((point) => point.registered));
    return points.map((point, index) => {
      const x = points.length === 1 ? 50 : index * 100 / (points.length - 1);
      return `${index ? 'L' : 'M'}${x} ${100 - point.registered * 96 / max}`;
    }).join(' ');
  }

  registrationArea(points: Point[]): string {
    return points.length > 1 ? `${this.registrationLine(points)} L100 100 L0 100 Z` : '';
  }

  selectRegistration(event: MouseEvent, points: Point[]): void {
    const target = event.currentTarget as SVGElement;
    const bounds = target.getBoundingClientRect();
    if (bounds.width > 0 && points.length) {
      const fraction = Math.min(1, Math.max(0, (event.clientX - bounds.left) / bounds.width));
      this.selectedRegistration.set(Math.round(fraction * (points.length - 1)));
    }
  }

  hasResetStages(counts: Record<string, number>): boolean {
    return this.resetStages.every((stage) => Number.isFinite(counts[stage]));
  }

  hasMessageChart(counts: Record<string, number>): boolean {
    return ['sent', 'delivered', 'read', 'unread'].every((key) => Number.isFinite(counts[key])) &&
      counts['read'] + counts['unread'] === counts['sent'];
  }

  messageTotal(counts: Record<string, number>): number {
    return Math.max(1, counts['sent']);
  }

  messagePercent(counts: Record<string, number>, key: 'read' | 'unread'): number {
    return 100 * counts[key] / this.messageTotal(counts);
  }

  resetTotal(counts: Record<string, number>): number {
    return Math.max(1, counts['requested']);
  }

  heatmapOpacity(cells: HeatmapCell[], day: number, hour: number): number {
    const maximum = Math.max(1, ...cells.map((cell) => cell.sent));
    return 0.1 + 0.9 * cells[day * 24 + hour].sent / maximum;
  }

  heatmapLabel(cells: HeatmapCell[], day: number, hour: number): string {
    return `${this.weekdays[day]} ${String(hour).padStart(2, '0')}:00 UTC: ${cells[day * 24 + hour].sent}`;
  }

  metricLabel(key: string): string {
    const labels: Record<string, string> = {
      httpRequests: 'בקשות HTTP שהושלמו', httpRateLimited: 'תגובות HTTP 429', httpServerErrors: 'תגובות HTTP 5xx',
      httpP95UpperMs: 'גבול עליון p95 (מ״ש)', httpP99UpperMs: 'גבול עליון p99 (מ״ש)',
      httpP95AtLeastMs: 'p95 מעל (מ״ש)', httpP99AtLeastMs: 'p99 מעל (מ״ש)',
      readLatencySamples: 'דגימות זמן קריאה', medianReadLatencyMs: 'זמן חציוני עד קריאה (מ״ש)',
      syncLagSamples: 'הזמנות מסונכרנות עם תזמון', avgSyncLagSeconds: 'זמן סנכרון ממוצע (שניות)',
      backlogPending: 'ממתינות כעת', backlogProcessing: 'בטיפול כעת', backlogFailed: 'נכשלו כעת',
      oldestBacklogSeconds: 'גיל התור הישן ביותר (שניות)',
      firstNoteSamples: 'קריאות עם הערה מגורם אחר', firstNoteP50Seconds: 'הערה ראשונה מגורם אחר p50 (שניות)',
      firstNoteP90Seconds: 'הערה ראשונה מגורם אחר p90 (שניות)', resolutionSamples: 'קריאות סגורות עם היסטוריה',
      resolutionP50Seconds: 'מעבר אחרון לסיום p50 (שניות)', resolutionP90Seconds: 'מעבר אחרון לסיום p90 (שניות)',
      scanPassed: 'בדיקות שעברו', scanRejected: 'בדיקות שנדחו', scanErrors: 'שגיאות בבדיקה',
      scanKnownSizes: 'בדיקות עם גודל ידוע', scanBytes: 'בתים שנבדקו (גודל ידוע)',
      scanPassPercent: 'שיעור הצלחה בבדיקות שהושלמו (%)', scanRejectedPercent: 'שיעור דחייה בבדיקות שהושלמו (%)',
      openTickets: 'קריאות פתוחות בתקופה', atRisk: 'מתקרבות למועד שהוגדר', overdue: 'עברו את המועד שהוגדר',
      slaTargetMinutes: 'יעד SLA (דקות)', slaRiskWindowMinutes: 'חלון סיכון (דקות)',
      pendingPastExpiry: 'בקשות שלא הושלמו ותוקפן פג',
      direct: 'רשומות ללא מזהה קבוצה',
      dau: 'פעילים יומיים', wau: 'פעילים שבועיים', mau: 'פעילים חודשיים', stickinessPercent: 'DAU / MAU (%, מעוגל)',
      reportingUsers: 'משתמשים שדיווחו פלטפורמה', android: 'Android', ios: 'iOS כולל iPad',
      web: 'דפדפן', windows: 'Windows', macos: 'macOS', linux: 'Linux', fuchsia: 'Fuchsia',
      barcode: 'סריקות ברקוד', ocr: 'פעולות OCR שהושלמו',
      reportingDevices: 'דיווחים עדכניים', staleDevices: 'דיווחים לא עדכניים',
      outboxPending: 'ממתינות בדיווחים עדכניים', outboxRetrying: 'בניסיון חוזר בדיווחים עדכניים',
      streamConsumers: 'צרכנים', streamPending: 'ממתינות לאישור', streamLag: 'רשומות זרם שטרם נמסרו',
      fcmQueueWaiting: 'משימות ממתינות', fcmQueuePaused: 'משימות מושהות',
      fcmQueueActive: 'משימות פעילות', fcmQueueDelayed: 'משימות מושהות בזמן (כולל ניסיונות חוזרים)',
      fcmQueueFailed: 'משימות כושלות שנשמרו', fcmQueuePrioritized: 'משימות בעדיפות',
      fcmAccepted: 'ניסיונות FCM שהתקבלו', fcmFailed: 'ניסיונות FCM שנכשלו', fcmPruned: 'אסימוני FCM לא תקינים שהוסרו',
      webPushAccepted: 'ניסיונות דפדפן שהתקבלו', webPushFailed: 'ניסיונות דפדפן שנכשלו או דולגו',
      pushOpen: 'פתיחות התראות שדווחו', pushForegroundReceived: 'קבלות בחזית שדווחו',
      smsLogins: 'כניסות SMS', windowsLogins: 'כניסות Windows', sent: 'הודעות שנשלחו',
      delivered: 'מסירות שנרשמו', read: 'קריאות שנרשמו', unread: 'רשומות שלא נקראו',
      grouped: 'הודעות בקבוצות', attachments: 'עם קבצים מצורפים', tickets: 'קריאות',
      terminal: 'טופלו או נסגרו', open: 'פתוחות', requested: 'בקשות',
      birthYearVerified: 'שנת לידה אומתה', smsVerified: 'SMS אומת', encrypted: 'הוצפנו',
      adSuccess: 'AD הצליח', adFailed: 'AD נכשל', expired: 'פג תוקף', bookings: 'הזמנות',
      adLatencySamples: 'דגימות זמן AD מוצלחות', avgAdLatencySeconds: 'משך ממוצע עד השלמת AD (שניות)',
      pending: 'ממתינות', processing: 'בטיפול', failed: 'נכשלו', synced: 'סונכרנו',
      operationsOrders: 'הזמנות תפעול שנרשמו', operationsPending: 'ממתינות לסנכרון',
      operationsBookingRequests: 'בקשות הזמנה שנרשמו', operationsCancelRequests: 'בקשות ביטול שנרשמו',
      operationsProcessing: 'בטיפול סנכרון', operationsFailed: 'סנכרון נכשל', operationsSynced: 'סונכרנו',
      operationsSyncSamples: 'הזמנות מסונכרנות עם תזמון', operationsAvgSyncSeconds: 'זמן סנכרון ממוצע (שניות)',
      operationsBacklogPending: 'ממתינות כעת', operationsBacklogProcessing: 'בטיפול כעת',
      operationsBacklogFailed: 'נכשלו כעת', operationsOldestBacklogSeconds: 'גיל התור הישן ביותר (שניות)'
    };
    return labels[key] ?? key;
  }

  unmeasuredLabel(key: string): string {
    const labels: Record<string, string> = {
      pendingSuspended: 'משתמשים ממתינים ומושעים',
      dormantHighValue: 'משתמשים בעלי ערך שאינם פעילים',
      ipad: 'פילוח מכשירי iPad',
      pushDeliveryCtr: 'מסירת התראות ושיעור פתיחה',
      broadcastMessages: 'הודעות שידור בנפרד מהודעות קבוצתיות',
      staleThreads: 'שיחות שלא נענו או התיישנו',
      helpdeskDeflection: 'פניות שנפתרו בידי בינה מלאכותית',
      resetAbandonment: 'איפוסי סיסמה שננטשו',
      shuttleOutcomesCapacity: 'ביטולים, אי־הגעה וניצולת הסעות',
      offlineConflicts: 'התנגשויות סנכרון לא מקוון'
    };
    return labels[key] ?? key;
  }

  exportData(data: Dashboard, json: boolean): void {
    if (!this.allowed()) return;
    const csvCell = (value: string): string => {
      const safe = /^\s*[=+\-@]/.test(value) ? `'${value}` : value;
      return `"${safe.replace(/"/g, '""')}"`;
    };
    const lines = [
      'metric,value',
      ...Object.entries(data.filters).map(([key, value]) => `${csvCell(key)},${csvCell(value)}`),
      ...Object.entries(data.summary.users).map(([key, value]) => `${key},${value}`),
      '', 'day,registered',
      ...data.registration.map((point) => `${point.day},${point.registered}`),
      '', 'section_metric,value',
      ...Object.entries(data.sections).flatMap(([name, section]) =>
        section.available && section.counts
          ? Object.entries(section.counts).map(([key, value]) => `${csvCell(`${name}_${key}`)},${value}`)
          : [`${csvCell(name)},unavailable`]),
      ...data.unmeasured.map((name) => `${csvCell(name)},not_collected`),
      '', 'weekday_utc,hour_utc,messages_sent',
      ...(data.heatmap?.map((cell) => `${cell.weekday},${cell.hour},${cell.sent}`) ?? ['unavailable'])
    ];
    const blob = new Blob([json ? JSON.stringify(data, null, 2) : lines.join('\r\n')],
      { type: json ? 'application/json' : 'text/csv' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = `analytics.${json ? 'json' : 'csv'}`;
    link.click();
    URL.revokeObjectURL(url);
  }
}
