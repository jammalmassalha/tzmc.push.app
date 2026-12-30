import { signal } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { provideRouter } from '@angular/router';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { ChatStoreService } from '../../core/services/chat-store.service';
import { ChatApiService } from '../../core/services/chat-api.service';
import { RealtimeTransportService } from '../../core/services/realtime-transport.service';
import { AnalyticsDashboardComponent } from './analytics-dashboard.component';

describe('analytics access', () => {
  afterEach(() => vi.restoreAllMocks());

  it('uses the server session capability and denies missing or revoked capability', async () => {
    const api = new ChatApiService();
    const fetchSpy = vi.spyOn(globalThis, 'fetch')
      .mockResolvedValueOnce(new Response(JSON.stringify({
        authenticated: true, user: '0505203520', canViewAnalytics: true
      })))
      .mockResolvedValueOnce(new Response(JSON.stringify({
        authenticated: true, user: '0505203520'
      })))
      .mockResolvedValueOnce(new Response(JSON.stringify({
        authenticated: true, user: '0505203520', canViewAnalytics: false
      })));
    await api.getSessionUser();
    expect(api.analyticsAccess()).toBe(true);
    await api.getSessionUser();
    expect(api.analyticsAccess()).toBe(false);
    await api.getSessionUser();
    expect(api.analyticsAccess()).toBe(false);
    expect(fetchSpy).toHaveBeenCalledTimes(3);
  });

  it('does not request analytics for a non-allowlisted user', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');
    await TestBed.configureTestingModule({
      imports: [AnalyticsDashboardComponent],
      providers: [
        provideRouter([]),
        { provide: ChatApiService, useValue: { analyticsAccess: signal(false) } },
        { provide: ChatStoreService, useValue: {
          currentUser: signal('0500000000'),
          isAuthenticated: () => true
        } }
      ]
    }).compileComponents();
    const fixture = TestBed.createComponent(AnalyticsDashboardComponent);
    fixture.detectChanges();
    await fixture.whenStable();
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(fixture.nativeElement.textContent).toContain('הגישה נדחתה');
    fixture.destroy();
  });

  it('shows UTC message buckets and reset stages from available data', async () => {
    const cells = Array.from({ length: 168 }, (_, index) => ({
      weekday: Math.floor(index / 24), hour: index % 24, sent: index === 0 ? 3 : 0
    }));
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = String(input);
      const body = url.includes('/failed-resets') ? { rows: [{ id: 7, error_code: '0x80070005' }] }
        : url.includes('/message-heatmap') ? { timezone: 'UTC', cells }
        : url.includes('/summary') ? { users: { total: 3, approved: 2, statusZero: 1, registered: 1, previousRegistered: 3, registeredToday: 1, registeredLast7Days: 2, registeredLast30Days: 3 } }
        : url.includes('/timeseries') ? { registration: [
          { day: '2026-12-29', registered: 2 }, { day: '2026-12-30', registered: 1 }
        ] }
        : { unmeasured: ['pushDeliveryCtr'], sections: {
          passwordReset: { available: true, counts: {
            requested: 3, birthYearVerified: 2, smsVerified: 1, encrypted: 1, adSuccess: 1
          } },
          messages: { available: true, counts: { sent: 3, delivered: 2, read: 1, unread: 2 } },
          workerStream: { available: true, counts: { streamLag: 7 } }
        } };
      return new Response(JSON.stringify(body));
    });
    await TestBed.configureTestingModule({
      imports: [AnalyticsDashboardComponent],
      providers: [
        provideRouter([]),
        { provide: ChatApiService, useValue: { analyticsAccess: signal(true) } },
        { provide: ChatStoreService, useValue: { isAuthenticated: () => true } }
      ]
    }).compileComponents();
    const fixture = TestBed.createComponent(AnalyticsDashboardComponent);
    fixture.detectChanges();
    await fixture.componentInstance.refresh();
    await fixture.whenStable();
    fixture.detectChanges();
    expect(fixture.nativeElement.querySelectorAll('.heatmap-cell').length).toBe(168);
    expect(fixture.nativeElement.querySelector('.heatmap-cell').title).toContain('00:00 UTC: 3');
    expect(fixture.nativeElement.querySelectorAll('.reset-stage').length).toBe(5);
    expect(fixture.nativeElement.querySelector('.message-chart').getAttribute('aria-label')).toContain('קריאות: 1');
    expect(fixture.nativeElement.textContent).toContain('-2 לעומת התקופה הקודמת');
    expect(fixture.nativeElement.textContent).toContain('נרשמו היום (UTC)');
    expect(fixture.nativeElement.textContent).toContain('רשומות זרם שטרם נמסרו');
    expect(fixture.nativeElement.textContent).toContain('מסירת התראות ושיעור פתיחה');
    expect(fixture.nativeElement.textContent).toContain('אין פירוש הדבר שערכם אפס');
    const registrationSlider = fixture.nativeElement.querySelector('input[aria-label="בחירת יום רישום"]') as HTMLInputElement;
    expect(registrationSlider.getAttribute('aria-valuetext')).toBe('2026-12-29: 2');
    registrationSlider.value = '1';
    registrationSlider.dispatchEvent(new Event('input'));
    fixture.detectChanges();
    expect(registrationSlider.getAttribute('aria-valuetext')).toBe('2026-12-30: 1');
    expect(fixture.nativeElement.querySelector('.registration-area').getAttribute('d')).toContain('L100 100');
    const chart = fixture.nativeElement.querySelector('.registration-chart') as SVGElement;
    vi.spyOn(chart, 'getBoundingClientRect').mockReturnValue({ left: 0, width: 100 } as DOMRect);
    chart.dispatchEvent(new MouseEvent('click', { clientX: 0 }));
    fixture.detectChanges();
    expect(registrationSlider.getAttribute('aria-valuetext')).toBe('2026-12-29: 2');
    fixture.componentInstance.setPlatform('ios');
    fixture.componentInstance.departmentDraft.set('IT');
    fixture.componentInstance.applyDepartment();
    await fixture.whenStable();
    const breakdown = fetchSpy.mock.calls.map((call) => String(call[0])).filter((url) => url.includes('/breakdowns')).at(-1);
    expect(breakdown).toContain('platform=ios');
    expect(breakdown).toContain('department=IT');
    const summary = fetchSpy.mock.calls.map((call) => String(call[0])).filter((url) => url.includes('/summary')).at(-1);
    expect(summary).not.toContain('platform=');
    expect(summary).not.toContain('department=');
    expect(fixture.componentInstance.data()?.filters['department']).toBe('IT');
    fixture.componentInstance.detailKind.set('failed-resets');
    await fixture.componentInstance.loadDetail();
    fixture.detectChanges();
    expect(fixture.nativeElement.querySelector('.detail-row').textContent).toContain('0x80070005');
    expect(String(fetchSpy.mock.calls.at(-1)?.[0])).toContain('/failed-resets?range=7d');
    fixture.componentInstance.detailKind.set('user-activity');
    fixture.componentInstance.detailUser.set('invalid');
    const calls = fetchSpy.mock.calls.length;
    await fixture.componentInstance.loadDetail();
    expect(fetchSpy.mock.calls.length).toBe(calls);
    expect(fixture.componentInstance.detailError()).toBe('מספר טלפון לא תקין');
    const refresh = vi.spyOn(fixture.componentInstance, 'refresh').mockResolvedValue();
    const realtime = TestBed.inject(RealtimeTransportService);
    realtime.analyticsInvalidation$.next();
    expect(refresh).toHaveBeenCalledTimes(1);
    fixture.componentInstance.live.set(false);
    realtime.analyticsInvalidation$.next();
    expect(refresh).toHaveBeenCalledTimes(1);
    fixture.destroy();
    realtime.analyticsInvalidation$.next();
    expect(refresh).toHaveBeenCalledTimes(1);
  });
});
