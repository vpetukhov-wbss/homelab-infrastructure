import { ChangeDetectionStrategy, Component, signal } from '@angular/core';
import { ComponentFixture, TestBed } from '@angular/core/testing';
import { Router, provideRouter } from '@angular/router';
import { beforeEach, describe, expect, it } from 'vitest';
import { App } from './app';
import { OverviewStore } from './pulse/overview-store';
import { VisitorsStore } from './pulse/visitors-store';

@Component({ template: 'a page', changeDetection: ChangeDetectionStrategy.OnPush })
class AnyPage {}

describe('The frame round the pages', () => {
  let fixture: ComponentFixture<App>;

  beforeEach(() => {
    const nothing = { snapshot: signal(undefined), unavailable: signal(false) };
    TestBed.configureTestingModule({
      providers: [
        provideRouter([{ path: '**', component: AnyPage }]),
        { provide: OverviewStore, useValue: { ...nothing, status: signal('Connecting') } },
        { provide: VisitorsStore, useValue: nothing },
      ],
    });
    fixture = TestBed.createComponent(App);
  });

  const frame = async (address: string) => {
    await TestBed.inject(Router).navigateByUrl(address);
    await fixture.whenStable();
    const page = fixture.nativeElement as HTMLElement;
    return {
      whole: page.querySelector('.page-frame')!.classList.contains('whole-width'),
      visitors: page.querySelector('app-visitors-panel') !== null,
      tab: page.querySelector('.tabs [aria-current="page"]')?.textContent?.trim(),
    };
  };

  it('gives the Sites pages the whole width and keeps the visitors beside the others', async () => {
    const sites = { whole: true, visitors: false, tab: 'Sites' };
    expect(await frame('/sites')).toEqual(sites);
    expect(await frame('/sites/first')).toEqual(sites);
    expect(await frame('/sites?from=here')).toEqual(sites);
    expect(await frame('/machines')).toEqual({ whole: false, visitors: true, tab: 'Machines' });
    expect(await frame('/sites-of-others')).toMatchObject({ whole: false, visitors: true });
    expect(await frame('/')).toEqual({ whole: false, visitors: true, tab: 'Overview' });
  });
});
