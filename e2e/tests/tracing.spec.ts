import { test, expect } from '@playwright/test';
import { NODE_NAME, ensureConnected, waitForLiveView } from './fixtures';
import { rpc, rpcOk } from './supervision_tree_helpers';

const sel = {
  stop: '#session-stop',
  confirmStop: '#stop-session-modal-confirm',
  resume: '#session-resume',
  rows: '#session-log-rows tr[id^="entry-"]',
  liveBadge: '#session-log .badge-success',
  indicator: '#tracing-indicator',
  back: '#session-header-back',
  traceTimes: '#session-log-rows td[id$="-time"][phx-click]',
  eventPanelClose: '#event-panel-close',
  search: '#log-search',
  setParameters: '#session-set-parameters',
  configModal: '#config-modal',
  configClose: '#config-close',
  configModule: '#config_module',
  configFunction: '#config_function',
  configArity: '#config_arity',
  configStart: '#config-start',
  maxEvents: '#config_max_events',
  sessionMfa: '#session-mfa',
  moduleOptions: '#suggest-module-list [role=option]',
  functionList: '#suggest-function-list',
  lookupOption: '#suggest-function-list [phx-value-pick="lookup/1"]',
  selectedProcesses: '#config_processes_pids',
  configPids: '#config_pids',
  processQuery: '#process_query',
  processList: '#suggest-process-list',
  processOptions: '#suggest-process-list [role=option]',
  processChips: '#config-pids-chips li',
  configTitle: '#config-modal-title',
  configSave: '#config-save',
  returnTrace: '#config_return_trace',
  matchSpecEnabled: '#config_match_spec_enabled',
  matchSpecElixir: '#config_match_spec_syntax_elixir',
  matchSpecText: '#config-match-spec-editor-content',
  matchSpecSource: '#config_match_spec_source',
  matchSpecChip: '#session-chip-match_spec',
  sessionEdit: '#session-edit',
};

test.describe('TracingSessionLive', () => {
  // The Tracer holds one active session, so parallel tests replace each other's.
  test.describe.configure({ mode: 'default' });

  test.beforeEach(async ({ page }) => {
    await ensureConnected(page);
  });

  test.afterEach(() => {
    rpcOk('mock_app_ctl trace_close []');
  });

  test('opens a running session and streams its rows', async ({ page }) => {
    const id = rpc('mock_app_ctl trace_session [false]');
    const sessionUrl = `/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`;

    await page.goto(sessionUrl);
    await waitForLiveView(page);

    await expect(page.locator(sel.stop)).toBeVisible();
    await expect(page.locator(sel.liveBadge)).toBeVisible();
    await expect(page.locator(sel.indicator)).toHaveAttribute(
      'href',
      sessionUrl
    );

    const rows = page.locator(sel.rows);
    await expect(async () => {
      expect(await rows.count()).toBeGreaterThan(4);
    }).toPass();

    const shown = await rows.count();
    await expect(async () => {
      expect(await rows.count()).toBeGreaterThan(shown);
    }).toPass();

    await page.locator(sel.stop).click();
    await page.locator(sel.confirmStop).click();
    await expect(page.locator(sel.resume)).toBeVisible();
    await expect(page.locator(sel.liveBadge)).toBeHidden();
  });

  test('configures and starts a session from the parameters modal', async ({
    page,
  }) => {
    const id = rpc('mock_app_ctl trace_create []');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);

    await page.locator(sel.setParameters).click();
    await expect(page.locator(sel.configModule)).toBeFocused();
    await page.locator(sel.configModal).click({ position: { x: 5, y: 5 } });
    await expect(page.locator(sel.configModal)).toBeHidden();

    await page.locator(sel.setParameters).click();
    await page.locator(sel.configClose).click();
    await expect(page.locator(sel.configModal)).toBeHidden();

    await page.locator(sel.setParameters).click();
    const fields = [
      [sel.configModule, 'mock_tracee'],
      [sel.configFunction, 'lookup'],
      [sel.configArity, '1'],
    ];
    await expect(async () => {
      for (const [field, value] of fields) {
        await page.locator(field).fill(value, { timeout: 500 });
        await expect(page.locator(field)).toHaveValue(value, { timeout: 500 });
      }
    }).toPass({ timeout: 2000 });
    await page.locator(sel.configStart).click();

    await expect(page.locator(sel.configModal)).toBeHidden();
    await expect(page.locator(sel.stop)).toBeVisible();
  });

  test('highlights a typed match spec, locks Return values and saves it', async ({
    page,
  }) => {
    const spec = 'fn [key] when key > 10 -> return_trace() end';
    const id = rpc('mock_app_ctl trace_create []');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);

    await page.locator(sel.setParameters).click();
    await page.locator(sel.configModule).fill('mock_tracee');
    await page.locator(sel.configTitle).click();
    const text = page.locator(sel.matchSpecText);
    await expect(text).toHaveAttribute('contenteditable', 'false');
    await expect(text).toHaveAttribute(
      'aria-describedby',
      'config-match-spec-editor-errors'
    );

    await page.locator(sel.matchSpecEnabled).check();
    await expect(text).toHaveAttribute('contenteditable', 'true');
    await page.locator(sel.matchSpecElixir).check();
    await text.click();
    await page.keyboard.insertText(spec);

    await expect(page.locator(sel.matchSpecSource)).toHaveValue(spec);
    await expect(
      page.locator(`${sel.matchSpecText} span`, { hasText: /^fn$/ })
    ).toBeVisible();
    await expect(
      page.locator(`${sel.matchSpecText} span`, { hasText: /^key$/ })
    ).toHaveCount(0);
    await expect(page.locator(sel.returnTrace)).toBeDisabled();
    await expect(page.locator(sel.returnTrace)).toBeChecked();

    await page.locator(sel.configSave).click();
    await expect(page.locator(sel.configModal)).toBeHidden();
    await expect(page.locator(sel.matchSpecChip)).toContainText(spec);

    await page.locator(sel.sessionEdit).click();
    await expect(text).toHaveText(spec);

    await page.locator(sel.matchSpecEnabled).uncheck();
    await expect(text).toHaveAttribute('contenteditable', 'false');
    await expect(text).toHaveText(spec);
  });

  test('keeps a match spec within its length limit', async ({ page }) => {
    const id = rpc('mock_app_ctl trace_create []');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);

    await page.locator(sel.setParameters).click();
    await page.locator(sel.matchSpecEnabled).check();
    const text = page.locator(sel.matchSpecText);
    await expect(text).toHaveAttribute('contenteditable', 'true');
    await text.click();
    const full = 'x'.repeat(4096);
    await page.keyboard.insertText(full);
    await page.keyboard.insertText('y'.repeat(10_000_000));

    await expect(page.locator(sel.matchSpecSource)).toHaveValue(full);
    await expect(page.locator(sel.configModal)).toBeVisible();
  });

  test('picks the top module and function suggestion with Enter', async ({
    page,
  }) => {
    const id = rpc('mock_app_ctl trace_create []');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);
    await page.locator(sel.setParameters).click();

    const module = page.locator(sel.configModule);
    await module.pressSequentially('mock_tracee');
    const topModule = page.locator(sel.moduleOptions).first();
    await expect(topModule).toHaveAttribute('phx-value-pick', 'mock_tracee');
    await expect(topModule).toHaveAttribute('aria-selected', 'true');
    await expect(topModule.locator('kbd')).toBeVisible();
    await module.dispatchEvent('keydown', { key: 'Enter', isComposing: true });
    await expect(topModule).toBeVisible();
    await module.press('Escape');
    await expect(topModule).toBeHidden();
    await module.press('ArrowDown');
    await expect(topModule).toHaveAttribute('aria-selected', 'true');
    await module.press('Enter');
    await expect(module).toHaveValue('mock_tracee');
    await expect(page.locator(sel.moduleOptions)).toHaveCount(0);
    await expect(page.locator(sel.configModal)).toBeVisible();

    const fn = page.locator(sel.configFunction);
    const functions = page.locator(sel.functionList + ' [role=option]');
    await fn.focus();
    await expect(functions.first()).toBeVisible();
    await expect(
      page.locator(sel.functionList + ' [aria-selected=true]')
    ).toHaveCount(0);
    await fn.pressSequentially('lookup');
    await expect(functions).toHaveCount(1);
    await expect(page.locator(sel.lookupOption)).toHaveAttribute(
      'aria-selected',
      'true'
    );
    await fn.press('Enter');
    await expect(fn).toHaveValue('lookup');
    await expect(page.locator(sel.functionList)).toBeHidden();
    await expect(page.locator(sel.configModal)).toBeVisible();

    await fn.press('ArrowDown');
    await expect(page.locator(sel.functionList)).toBeVisible();
    await fn.press('Escape');
    await expect(page.locator(sel.functionList)).toBeHidden();
    await expect(page.locator(sel.configModal)).toBeVisible();
    await fn.press('Enter');
    await expect(page.locator(sel.configModal)).toBeHidden();
    await expect(page.locator(sel.sessionMfa)).toContainText('lookup/1');
  });

  test('keeps a closed list closed when Enter fails to save', async ({
    page,
  }) => {
    const id = rpc('mock_app_ctl trace_create []');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);
    await page.locator(sel.setParameters).click();

    for (const limit of ['max_events', 'max_rate', 'max_time']) {
      await page.locator(`#config_${limit}`).fill('');
    }
    const module = page.locator(sel.configModule);
    await module.pressSequentially('mock_t');
    await expect(page.locator(sel.moduleOptions).first()).toBeVisible();
    await module.press('Escape');
    await module.press('Enter');
    await expect(page.locator(sel.maxEvents)).toHaveClass(/input-error/);
    await expect(page.locator(sel.moduleOptions).first()).toBeHidden();
    await module.press('Enter');
    await expect(module).toHaveValue('mock_t');
    await expect(page.locator(sel.configModal)).toBeVisible();
  });

  test('adds a process with Enter, which never saves the form', async ({
    page,
  }) => {
    const id = rpc('mock_app_ctl trace_create []');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);
    await page.locator(sel.setParameters).click();

    await page.locator(sel.configModule).pressSequentially('mock_tracee');
    await expect(page.locator(sel.moduleOptions).first()).toBeVisible();
    await page.locator(sel.selectedProcesses).check();
    await expect(page.locator(sel.configPids)).toBeHidden();

    const query = page.locator(sel.processQuery);
    await query.pressSequentially('mock_');
    await expect(page.locator(sel.processOptions).nth(1)).toBeVisible();
    await expect(page.locator(sel.processList)).toBeInViewport({ ratio: 1 });
    const options = page.locator(sel.processOptions);
    await expect(options.first()).toHaveAttribute('aria-selected', 'true');
    const best = await options.first().boundingBox();
    const second = await options.nth(1).boundingBox();
    expect(best!.y).toBeGreaterThan(second!.y);
    await query.press('ArrowUp');
    await expect(options.nth(1)).toHaveAttribute('aria-selected', 'true');
    await query.pressSequentially('ets_owner');
    await expect(page.locator(sel.processOptions)).toHaveCount(1);
    await query.press('Enter');
    await expect(page.locator(sel.processChips)).toHaveCount(1);
    await expect(query).toHaveValue('');
    await expect(query).toBeFocused();

    await query.press('Enter');
    await expect(page.locator(sel.configModal)).toBeVisible();

    await page.locator(sel.processChips).getByRole('button').click();
    await expect(page.locator(sel.processChips)).toHaveCount(0);
    await expect(page.locator(sel.configModal)).toBeVisible();
  });

  test('aligns a row tooltip to the call / result column', async ({ page }) => {
    const id = rpc('mock_app_ctl trace_session [false]');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);

    const term = page.locator(`${sel.rows} [id$="-term"]`).first();
    await expect(term).toBeVisible();
    await page.locator(sel.stop).click();
    await page.locator(sel.confirmStop).click();
    await expect(page.locator(sel.resume)).toBeVisible();
    // The stop row lands in a later log flush and shifts the rows under the pointer.
    await expect(page.locator(sel.rows, { hasText: 'Stopped' })).toBeVisible();

    await term.hover();
    const tip = page.locator('#log-term-tip');
    await expect(tip).toHaveClass(/is-open/);

    const column = await term.locator('xpath=ancestor::td').boundingBox();
    const tipBox = await tip.boundingBox();
    expect(tipBox!.x).toBeCloseTo(column!.x, 0);
  });

  test(
    'keeps a row tooltip open over its children and hides it once a re-inserted row is left',
    { tag: '@webkit' },
    async ({ page }) => {
      await page.clock.install();
      const id = rpc('mock_app_ctl trace_session [false]');
      await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
      await waitForLiveView(page);

      const term = page.locator(`${sel.rows} [id$="-term"]`).first();
      await expect(term).toBeVisible();
      await page.locator(sel.stop).click();
      await page.locator(sel.confirmStop).click();
      await expect(page.locator(sel.resume)).toBeVisible();
      await expect(
        page.locator(sel.rows, { hasText: 'Stopped' })
      ).toBeVisible();

      await term.hover();
      const tip = page.locator('#log-term-tip');
      await expect(tip).toHaveClass(/is-open/);
      const box = (await term.boundingBox())!;
      await page.mouse.move(box.x + 2, box.y + box.height / 2, { steps: 10 });
      // Runs out the close grace period, which a mouseover on a child must not start.
      await page.clock.runFor(500);
      await expect(tip).toHaveClass(/is-open/);

      await term.evaluate((el) => {
        const row = el.closest('tr')!;
        row.parentNode!.insertBefore(row, row.nextSibling);
      });
      await page.locator(sel.search).hover();
      await expect(tip).not.toHaveClass(/is-open/);
    }
  );

  test('marks a search match in a shown row’s tooltip', async ({ page }) => {
    const id = rpc('mock_app_ctl trace_session [false]');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);

    const terms = page.locator(`${sel.rows} [id$="-term"]`);
    await expect(async () => {
      expect(await terms.count()).toBeGreaterThan(2);
    }).toPass();
    await page.locator(sel.stop).click();
    await page.locator(sel.confirmStop).click();
    await expect(page.locator(sel.resume)).toBeVisible();

    await page.locator(sel.search).fill('lookup');
    await expect(page.locator('#log-footer')).toContainText('matches in');
    await terms.first().hover();

    await expect(page.locator('#log-term-tip mark').first()).toHaveText(
      'lookup'
    );
  });

  test('focuses the search on / and keeps a / typed into it', async ({
    page,
  }) => {
    const id = rpc('mock_app_ctl trace_session [false]');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);
    await expect(page.locator(sel.rows).first()).toBeVisible();
    await expect(page.locator(sel.search)).toBeEnabled();

    await page.keyboard.press('/');
    await expect(page.locator(sel.search)).toBeFocused();

    await page.keyboard.press('/');
    await expect(page.locator(sel.search)).toHaveValue('/');
  });

  test('goes back to the page before, past every opened event', async ({
    page,
  }) => {
    const id = rpc('mock_app_ctl trace_session [false]');
    const processesUrl = `/node/${encodeURIComponent(NODE_NAME)}/processes`;
    const sessionUrl = `/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`;
    await page.goto(processesUrl);
    await waitForLiveView(page);
    await page.locator(sel.indicator).click();
    await expect(page).toHaveURL(sessionUrl);

    const times = page.locator(sel.traceTimes);
    await expect(async () => {
      expect(await times.count()).toBeGreaterThan(2);
    }).toPass();
    await page.locator(sel.stop).click();
    await page.locator(sel.confirmStop).click();
    await expect(page.locator(sel.resume)).toBeVisible();
    await expect(page.locator(sel.rows, { hasText: 'Stopped' })).toBeVisible();

    await times.last().click();
    await expect(page).toHaveURL(/seq=/);
    const opened = page.url();
    await times.first().click();
    await expect(page).not.toHaveURL(opened);
    await expect(page).toHaveURL(/seq=/);
    await times.first().click();
    await expect(page).toHaveURL(sessionUrl);
    await times.first().click();
    await expect(page).toHaveURL(/seq=/);
    await page.locator(sel.eventPanelClose).click();
    await expect(page).toHaveURL(sessionUrl);
    await times.first().click();
    await expect(page).toHaveURL(/seq=/);

    await page.locator(sel.back).click();
    await expect(page).toHaveURL(processesUrl);
  });

  test('keeps the log scrolled where it was as an event opens and closes', async ({
    page,
  }) => {
    const id = rpc('mock_app_ctl trace_session [false]');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`);
    await waitForLiveView(page);

    await expect(async () => {
      expect(await page.locator(sel.rows).count()).toBeGreaterThan(30);
    }).toPass();
    await page.locator(sel.stop).click();
    await page.locator(sel.confirmStop).click();
    await expect(page.locator(sel.resume)).toBeVisible();
    await expect(page.locator(sel.rows, { hasText: 'Stopped' })).toBeVisible();

    const oldest = page.locator(sel.traceTimes).last();
    await oldest.scrollIntoViewIfNeeded();
    await oldest.click();
    await expect(page).toHaveURL(/seq=/);
    await expect(page.locator(sel.eventPanelClose)).toBeVisible();
    await expect(oldest).toBeInViewport();

    await page.locator(sel.eventPanelClose).click();
    await expect(page).not.toHaveURL(/seq=/);
    await expect(oldest).toBeInViewport();
  });

  test('selects text in a row without opening its event', async ({ page }) => {
    const id = rpc('mock_app_ctl trace_session [false]');
    const sessionUrl = `/node/${encodeURIComponent(NODE_NAME)}/tracing/${id}`;
    await page.goto(sessionUrl);
    await waitForLiveView(page);

    const term = page.locator(`${sel.rows} [id$="-term"]`).first();
    await expect(term).toBeVisible();
    await page.locator(sel.stop).click();
    await page.locator(sel.confirmStop).click();
    await expect(page.locator(sel.resume)).toBeVisible();
    await expect(page.locator(sel.rows, { hasText: 'Stopped' })).toBeVisible();

    const box = (await term.boundingBox())!;
    const y = box.y + box.height / 2;
    await page.mouse.move(box.x + 2, y);
    await page.mouse.down();
    await page.mouse.move(box.x + 60, y, { steps: 5 });
    await page.mouse.up();
    expect(
      await page.evaluate(() => window.getSelection()!.toString())
    ).not.toBe('');

    // The server answers in order, so a click from the drag would be in the URL by now.
    await page.locator(sel.search).fill('lookup');
    await expect(page.locator('#log-footer')).toContainText('matches in');
    await expect(page).toHaveURL(sessionUrl);

    await term.click();
    await expect(page).toHaveURL(/seq=/);
  });

  test('shows an Activity bar’s value on hover and keeps it current', async ({
    page,
  }) => {
    rpc('mock_app_ctl trace_session [false]');
    await page.goto(`/node/${encodeURIComponent(NODE_NAME)}/tracing`);
    await waitForLiveView(page);

    await page.locator('#activity-bars [data-tip]').last().hover();
    const tip = page.locator('#activity-bars-tip');
    await expect(tip).toHaveClass(/is-open/);
    await expect(tip).toContainText('trace');

    // The live chart slides every second, so the bar under the pointer gets a new time.
    const shown = (await tip.textContent())!;
    await expect(tip).not.toHaveText(shown);
    await expect(tip).toHaveClass(/is-open/);
  });
});
