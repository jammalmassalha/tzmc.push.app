import { CommonModule } from '@angular/common';
import { Component, OnDestroy, OnInit, inject, signal } from '@angular/core';
import { RouterLink } from '@angular/router';
import { MatButtonModule } from '@angular/material/button';
import { MatCardModule } from '@angular/material/card';
import { MatIconModule } from '@angular/material/icon';
import { getNotifyBaseUrl, runtimeConfig } from '../../core/config/runtime-config';
import { ChatStoreService } from '../../core/services/chat-store.service';
import { ChatApiService } from '../../core/services/chat-api.service';

interface Summary {
  users: { total: number; approved: number; statusZero: number; registered: number };
}
interface Point { day: string; registered: number }
interface Section { available: boolean; counts?: Record<string, number> }
interface Dashboard {
  summary: Summary;
  registration: Point[];
  sections: Record<string, Section>;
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
            <label>מתאריך <input type="date" [value]="startDate()" (change)="startDate.set($any($event.target).value)"></label>
            <label>עד תאריך <input type="date" [value]="endDate()" (change)="endDate.set($any($event.target).value)"></label>
            <button mat-button (click)="refresh()">החל</button>
          }
          <button mat-button (click)="live.set(!live())">{{ live() ? 'עדכון חי' : 'מושהה' }}</button>
          <button mat-button (click)="refresh()"><mat-icon>refresh</mat-icon>רענון</button>
        </nav>
        @if (error()) { <p role="alert">לא ניתן לטעון נתונים. נסו שוב.</p> }
        @if (loading()) { <p aria-live="polite">טוען נתונים…</p> }
        @if (data(); as snapshot) {
          <p>נתוני הסטטוס עדכניים; הרישום מוצג לפי ימים ב־UTC.</p>
          <section class="grid" aria-label="סקירה כללית">
            @for (card of cards(snapshot.summary.users); track card.label) {
              <mat-card appearance="outlined">
                <mat-card-content>
                  <mat-icon>{{ card.icon }}</mat-icon>
                  <strong>{{ card.value }}</strong>
                  <span>{{ card.label }}</span>
                </mat-card-content>
              </mat-card>
            }
          </section>
          <mat-card appearance="outlined" class="section">
            <mat-card-content>
              <h2>רישומים לפי יום</h2>
              <div class="chart" role="img" aria-label="רישומים לפי יום">
                @for (point of snapshot.registration; track point.day) {
                  <div class="bar" [style.height.%]="barHeight(point.registered, snapshot.registration)"
                    [title]="point.day + ': ' + point.registered"></div>
                }
              </div>
            </mat-card-content>
          </mat-card>
          @for (section of sectionNames; track section.key) {
            <mat-card appearance="outlined" class="section">
              <mat-card-content>
                <h2>{{ section.label }}</h2>
                @if (snapshot.sections[section.key]; as details) {
                  @if (details.available) {
                    @for (count of details.counts | keyvalue; track count.key) {
                      <span class="count">{{ metricLabel(count.key) }}: {{ count.value }}</span>
                    }
                  } @else { <span>הנתונים אינם זמינים</span> }
                }
              </mat-card-content>
            </mat-card>
          }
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
    .grid mat-card-content { display: flex; flex-direction: column; gap: .5rem; padding: 1rem; }
    strong { font-size: 2rem; }
    .section { margin-top: 1rem; }
    .count { display: inline-block; margin: .25rem; padding: .5rem; border: 1px solid #aaa; border-radius: 1rem; }
    .chart { height: 150px; display: flex; gap: 2px; align-items: end; direction: ltr; }
    .bar { flex: 1; min-width: 1px; background: var(--mat-sys-primary, #0b57d0); }
  `]
})
export class AnalyticsDashboardComponent implements OnInit, OnDestroy {
  private readonly store = inject(ChatStoreService);
  private readonly api = inject(ChatApiService);
  readonly range = signal('7d');
  readonly startDate = signal(new Date(Date.now() - 6 * 86400000).toISOString().slice(0, 10));
  readonly endDate = signal(new Date().toISOString().slice(0, 10));
  readonly live = signal(true);
  readonly loading = signal(false);
  readonly error = signal(false);
  readonly data = signal<Dashboard | null>(null);
  readonly ranges = [
    { value: 'today', label: 'היום' },
    { value: '7d', label: '7 ימים' },
    { value: '30d', label: '30 ימים' }
  ];
  readonly sectionNames = [
    { key: 'activity', label: 'פעילות מאז תחילת איסוף הנתונים' },
    { key: 'messages', label: 'הודעות' },
    { key: 'helpdesk', label: 'מוקד תמיכה' },
    { key: 'passwordReset', label: 'איפוסי סיסמה' },
    { key: 'shuttle', label: 'הסעות' }
  ];
  private timer?: ReturnType<typeof setInterval>;
  private request?: AbortController;

  allowed(): boolean {
    return this.store.isAuthenticated() && this.api.analyticsAccess();
  }

  ngOnInit(): void {
    void this.refresh();
    this.timer = setInterval(() => { if (this.live()) void this.refresh(); }, 60000);
  }

  ngOnDestroy(): void {
    if (this.timer) clearInterval(this.timer);
    this.request?.abort();
  }

  setRange(range: string): void {
    this.range.set(range);
    void this.refresh();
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
    try {
      const responses = await Promise.all(['summary', 'timeseries', 'breakdowns'].map((endpoint) =>
        fetch(`${base}/${endpoint}${query}`, { credentials: 'include', signal: controller.signal })
      ));
      if (responses.some((response) => !response.ok)) throw new Error('Dashboard request failed');
      const [summary, timeseries, breakdowns] = await Promise.all(responses.map((response) => response.json()));
      if (this.allowed() && !controller.signal.aborted) {
        this.data.set({ summary, registration: timeseries.registration, sections: breakdowns.sections });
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

  cards(users: Summary['users']): Array<{ label: string; value: number; icon: string }> {
    return [
      { label: 'כלל הרשומים', value: users.total, icon: 'people' },
      { label: 'סטטוס מאושר', value: users.approved, icon: 'verified_user' },
      { label: 'סטטוס 0 ללא חריג', value: users.statusZero, icon: 'person' },
      { label: 'נרשמו בתקופה', value: users.registered, icon: 'person_add' }
    ];
  }

  barHeight(value: number, points: Point[]): number {
    return Math.max(value > 0 ? 2 : 0, value * 100 / Math.max(1, ...points.map((point) => point.registered)));
  }

  metricLabel(key: string): string {
    const labels: Record<string, string> = {
      dau: 'פעילים יומיים', wau: 'פעילים שבועיים', mau: 'פעילים חודשיים',
      smsLogins: 'כניסות SMS', windowsLogins: 'כניסות Windows', sent: 'הודעות שנשלחו',
      delivered: 'מסירות שנרשמו', read: 'קריאות שנרשמו', unread: 'רשומות שלא נקראו',
      grouped: 'הודעות בקבוצות', attachments: 'עם קבצים מצורפים', tickets: 'קריאות',
      terminal: 'טופלו או נסגרו', open: 'פתוחות', requested: 'בקשות',
      birthYearVerified: 'שנת לידה אומתה', smsVerified: 'SMS אומת', encrypted: 'הוצפנו',
      adSuccess: 'AD הצליח', adFailed: 'AD נכשל', expired: 'פג תוקף', bookings: 'הזמנות',
      pending: 'ממתינות', processing: 'בטיפול', failed: 'נכשלו', synced: 'סונכרנו'
    };
    return labels[key] ?? key;
  }

  exportData(data: Dashboard, json: boolean): void {
    if (!this.allowed()) return;
    const lines = [
      'metric,value',
      ...Object.entries(data.summary.users).map(([key, value]) => `${key},${value}`),
      '', 'day,registered',
      ...data.registration.map((point) => `${point.day},${point.registered}`),
      '', 'section_metric,value',
      ...Object.entries(data.sections).flatMap(([name, section]) =>
        section.available && section.counts
          ? Object.entries(section.counts).map(([key, value]) => `${name}_${key},${value}`)
          : [`${name},unavailable`])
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
