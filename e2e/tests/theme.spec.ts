import { test, expect } from '@playwright/test';
import { waitForLiveView } from './fixtures';

const sel = {
  auto: '#theme-setting [data-phx-theme="system"]',
  light: '#theme-setting [data-phx-theme="light"]',
  dark: '#theme-setting [data-phx-theme="dark"]',
};

test.describe('Theme', () => {
  test.use({ colorScheme: 'light' });

  test.beforeEach(async ({ page }) => {
    await page.goto('/settings');
    await waitForLiveView(page);
  });

  test('is dark until another theme is picked', async ({ page }) => {
    await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
    await expect(page.locator(sel.dark)).toHaveClass(/btn-primary/);
  });

  test('Auto follows the OS and survives a reload', async ({ page }) => {
    const html = page.locator('html');

    await page.locator(sel.auto).click();
    await expect(html).toHaveAttribute('data-theme', 'light');
    await expect(page.locator(sel.auto)).toHaveClass(/btn-primary/);

    await page.reload();
    await waitForLiveView(page);
    await expect(html).toHaveAttribute('data-theme', 'light');
    await expect(page.locator(sel.auto)).toHaveClass(/btn-primary/);

    await page.emulateMedia({ colorScheme: 'dark' });
    await expect(html).toHaveAttribute('data-theme', 'dark');
  });

  test('a picked theme survives a reload', async ({ page }) => {
    const html = page.locator('html');

    await page.locator(sel.light).click();
    await expect(html).toHaveAttribute('data-theme', 'light');

    await page.reload();
    await waitForLiveView(page);
    await expect(html).toHaveAttribute('data-theme', 'light');
    await expect(page.locator(sel.light)).toHaveClass(/btn-primary/);
  });
});
