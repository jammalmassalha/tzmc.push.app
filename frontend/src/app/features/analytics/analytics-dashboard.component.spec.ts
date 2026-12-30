import { signal } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { provideRouter } from '@angular/router';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { ChatStoreService } from '../../core/services/chat-store.service';
import { ChatApiService } from '../../core/services/chat-api.service';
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
});
