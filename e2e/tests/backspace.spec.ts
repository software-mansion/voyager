import { test, expect, type Page } from '@playwright/test';
import { waitForLiveView } from './fixtures';

const sel = {
  storageLimitInput: '#trace_storage_limit_mb',
  telemetryToggle: '#telemetry-toggle',
};

type TestWindow = {
  __TAURI_INTERNALS__?: unknown;
  lastKeydownPrevented?: boolean;
};

async function backspacePrevented(page: Page) {
  await page.keyboard.press('Backspace');
  return page.evaluate(() => (window as TestWindow).lastKeydownPrevented);
}

// Only WKWebView navigates on Backspace, so the tests read `defaultPrevented`, which it honours.
test.describe('Desktop app › Backspace', () => {
  test.beforeEach(async ({ page }) => {
    await page.addInitScript(() => {
      const w = window as TestWindow;
      w.__TAURI_INTERNALS__ = { invoke: async () => null };
      window.addEventListener('keydown', (e) => {
        w.lastKeydownPrevented = e.defaultPrevented;
      });
    });
    await page.goto('/settings');
    await waitForLiveView(page);
  });

  test('does not go back when nothing is focused', async ({ page }) => {
    expect(await backspacePrevented(page)).toBe(true);
  });

  test('does not go back from a focused checkbox', async ({ page }) => {
    const toggle = page.locator(sel.telemetryToggle);
    await toggle.focus();
    await expect(toggle).toBeFocused();
    expect(await backspacePrevented(page)).toBe(true);
  });

  test('deletes in a text field', async ({ page }) => {
    const input = page.locator(sel.storageLimitInput);
    await input.fill('123');
    await input.press('Backspace');
    await expect(input).toHaveValue('12');
  });
});
