// Persona: Member + Platform admin — the feedback board.
//
// A member sends a suggestion, reads it in the modal and comments on their own
// thread; an admin replies and sets the status; the mails land on both sides and
// the link in the author's mail opens that report's modal on load. A bug report
// carries a severity and a screenshot, and no other member can write on it.
const { test, expect } = require('@playwright/test');
const { credentials, openAccountMenu, signInAtPortal, signOutAtPortal } = require('../helpers/auth');
const { waitForMessage, messageText, messageHtml } = require('../helpers/smtp4dev');

// A one-pixel PNG: real bytes, so the server recognises it by its magic number.
const PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  'base64',
);
const FROM_PAGE = { origin: 'https://talos-cloud.local' };

test('a member sends a suggestion and an admin answers it', async ({ browser }) => {
  test.setTimeout(180_000);
  const member = credentials('user');
  const admin = credentials('admin');
  const stamp = Date.now().toString(36);
  const title = `E2E status page ${stamp}`;
  const description = `One page that says whether each app is up (${stamp}).`;
  const authorComment = `Author note ${stamp}`;
  const adminReply = `Reply from the team ${stamp}`;
  const since = new Date(Date.now() - 5_000);

  const memberContext = await browser.newContext({ ignoreHTTPSErrors: true });
  const memberPage = await memberContext.newPage();
  await signInAtPortal(memberPage, member);

  // The header's Feedback tile opens the board and becomes the current app.
  await openAccountMenu(memberPage);
  const feedbackTile = memberPage.getByRole('link', { name: 'Feedback', exact: true });
  await expect(feedbackTile).toBeVisible();
  await feedbackTile.click();
  await expect(memberPage).toHaveURL(/talos-cloud\.local\/feedback$/);
  await expect(memberPage.locator('[data-current-app]')).toHaveText('Feedback');
  await expect(memberPage.getByRole('heading', { name: 'Feedback', exact: true })).toBeVisible();
  await expect(memberPage.locator('[data-feedback-content]')).toBeVisible();
  await expect(memberPage.locator('[data-bug-fields]')).toBeHidden();

  // A suggestion: type, title and description, no severity or screenshot.
  await memberPage.locator('#feedback-title').fill(title);
  await memberPage.locator('#feedback-description').fill(description);
  await memberPage.getByRole('button', { name: 'Send feedback' }).click();
  await expect(memberPage.locator('[data-feedback-note]')).toHaveText('Thanks — your feedback was sent.');

  const row = memberPage.locator('[data-feedback-list] li', { hasText: title });
  await expect(row).toBeVisible();
  await expect(row).toContainText('Suggestion');
  await expect(row).toContainText('New');
  await expect(row).toContainText('by user1');

  // The type filters narrow the list server-side.
  await memberPage.getByRole('button', { name: 'Bugs', exact: true }).click();
  await expect(memberPage.locator('[data-feedback-list] li', { hasText: title })).toHaveCount(0);
  await memberPage.getByRole('button', { name: 'Suggestions', exact: true }).click();
  await expect(memberPage.locator('[data-feedback-list] li', { hasText: title })).toBeVisible();
  await memberPage.getByRole('button', { name: 'All', exact: true }).click();
  await expect(memberPage.locator('[data-feedback-list] li', { hasText: title })).toBeVisible();

  // The modal shows the description and the empty thread; the author may comment.
  await memberPage
    .locator('[data-feedback-list] li', { hasText: title })
    .getByRole('button', { name: title, exact: true })
    .click();
  const dialog = memberPage.locator('[data-feedback-dialog]');
  await expect(dialog).toBeVisible();
  await expect(dialog.locator('[data-dialog-title]')).toHaveText(title);
  await expect(dialog.locator('[data-dialog-description]')).toHaveText(description);
  await expect(dialog.locator('[data-dialog-badges]')).toContainText('Suggestion');
  await expect(dialog.locator('[data-dialog-badges]')).toContainText('New');
  await expect(dialog.locator('[data-thread-empty]')).toBeVisible();
  await expect(dialog.locator('[data-comment-form]')).toBeVisible();
  await expect(dialog.locator('[data-admin-area]')).toBeHidden();
  await expect(dialog.locator('[data-comment-hint]')).toBeHidden();

  await dialog.locator('#feedback-comment').fill(authorComment);
  await dialog.getByRole('button', { name: 'Post comment' }).click();
  await expect(dialog.locator('[data-dialog-note]')).toHaveText('Comment posted.');
  await expect(dialog.locator('[data-dialog-thread]')).toContainText(authorComment);
  await expect(dialog.locator('[data-dialog-thread]')).toContainText('user1');

  // The link names the report and survives a reload, opening the same modal.
  const reportId = new URL(memberPage.url()).searchParams.get('feedback');
  expect(reportId).toBeTruthy();
  await memberPage.reload();
  await expect(memberPage.locator('[data-feedback-dialog]')).toBeVisible();
  await expect(memberPage.locator('[data-dialog-title]')).toHaveText(title);
  await memberPage.locator('[data-feedback-dialog]').getByRole('button', { name: 'Close' }).click();
  await expect(memberPage.locator('[data-feedback-dialog]')).toBeHidden();
  await expect.poll(() => new URL(memberPage.url()).searchParams.get('feedback')).toBeNull();

  // The admin sees the report, replies and sets the status.
  const adminContext = await browser.newContext({ ignoreHTTPSErrors: true });
  const adminPage = await adminContext.newPage();
  await signInAtPortal(adminPage, admin);
  await adminPage.goto('https://talos-cloud.local/feedback');
  const adminRow = adminPage.locator('[data-feedback-list] li', { hasText: title });
  await expect(adminRow).toBeVisible();
  await adminRow.getByRole('button', { name: title, exact: true }).click();
  const adminDialog = adminPage.locator('[data-feedback-dialog]');
  await expect(adminDialog.locator('[data-dialog-thread]')).toContainText(authorComment);
  await expect(adminDialog.locator('[data-admin-area]')).toBeVisible();
  await adminDialog.locator('#feedback-comment').fill(adminReply);
  await adminDialog.getByRole('button', { name: 'Post comment' }).click();
  await expect(adminDialog.locator('[data-dialog-thread]')).toContainText(adminReply);
  await expect(adminDialog.locator('[data-dialog-thread]')).toContainText('Admin');
  await adminDialog.locator('#feedback-status').selectOption('approved');
  await adminDialog.getByRole('button', { name: 'Save status' }).click();
  await expect(adminDialog.locator('[data-dialog-note]')).toHaveText('Status saved.');
  await expect(adminDialog.locator('[data-dialog-badges]')).toContainText('Approved');
  await adminDialog.getByRole('button', { name: 'Close' }).click();

  // The member sees the reply and the new status after a reload.
  await memberPage.goto('https://talos-cloud.local/feedback');
  const refreshed = memberPage.locator('[data-feedback-list] li', { hasText: title });
  await expect(refreshed).toContainText('Approved');
  await refreshed.getByRole('button', { name: title, exact: true }).click();
  await expect(memberPage.locator('[data-dialog-thread]')).toContainText(adminReply);
  await expect(memberPage.locator('[data-admin-area]')).toBeHidden();
  await expect(memberPage.locator('[data-dialog-badges]')).toContainText('Approved');
  await memberPage.locator('[data-feedback-dialog]').getByRole('button', { name: 'Close' }).click();
  await expect(memberPage.locator('[data-feedback-dialog]')).toBeHidden();

  // The admin got the prefixed mails; the author got unprefixed ones, linking to the report.
  const adminRequest = adminPage.request;
  const reportMail = await waitForMessage(adminRequest, {
    to: admin.username,
    subject: `[SUGGESTION] New report: ${title}`,
    since,
  });
  expect(await messageText(adminRequest, reportMail.id)).toContain(description);
  const reportHtml = await messageHtml(adminRequest, reportMail.id);
  expect(reportHtml).toContain(`/feedback?feedback=${encodeURIComponent(reportId)}`);

  const commentMail = await waitForMessage(adminRequest, {
    to: admin.username,
    subject: `[SUGGESTION] New comment: ${title}`,
    since,
  });
  expect(await messageText(adminRequest, commentMail.id)).toContain(authorComment);

  const replyMail = await waitForMessage(adminRequest, {
    to: member.username,
    subject: 'Your suggestion has a new reply - Talos Cloud',
    since,
  });
  expect(String(replyMail.subject).startsWith('[')).toBe(false);
  expect(await messageText(adminRequest, replyMail.id)).toContain(adminReply);

  const statusMail = await waitForMessage(adminRequest, {
    to: member.username,
    subject: 'Your suggestion is now approved - Talos Cloud',
    since,
  });
  const statusHtml = await messageHtml(adminRequest, statusMail.id);
  expect(statusHtml).toContain(`/feedback?feedback=${encodeURIComponent(reportId)}`);

  // Signing out wipes the board from the document.
  await signOutAtPortal(memberPage);
  await expect(memberPage.locator('[data-feedback-content]')).toBeHidden();
  await expect(memberPage.locator('[data-feedback-list] li')).toHaveCount(0);

  await adminContext.close();
  await memberContext.close();
});

test('a bug report carries a severity and a screenshot only its author and admins may join', async ({
  browser,
}) => {
  test.setTimeout(180_000);
  const member = credentials('user');
  const other = credentials('user2');
  const admin = credentials('admin');
  const stamp = Date.now().toString(36);
  const title = `E2E upload fails ${stamp}`;
  const since = new Date(Date.now() - 5_000);

  const memberContext = await browser.newContext({ ignoreHTTPSErrors: true });
  const memberPage = await memberContext.newPage();
  await signInAtPortal(memberPage, member);
  await memberPage.goto('https://talos-cloud.local/feedback');
  await expect(memberPage.locator('[data-feedback-content]')).toBeVisible();

  // Choosing the bug type reveals the severity and the screenshot fields.
  await memberPage.locator('#feedback-type').selectOption('bug');
  await expect(memberPage.locator('[data-bug-fields]')).toBeVisible();
  await memberPage.locator('#feedback-title').fill(title);
  await memberPage.locator('#feedback-description').fill(`Saving a file returns a 500 (${stamp}).`);
  await memberPage.locator('#feedback-severity').selectOption('blocker');
  await memberPage.locator('#feedback-screenshots').setInputFiles({
    name: 'shot.png',
    mimeType: 'image/png',
    buffer: PNG,
  });
  await memberPage.getByRole('button', { name: 'Send feedback' }).click();
  await expect(memberPage.locator('[data-feedback-note]')).toHaveText('Thanks — your feedback was sent.');

  const row = memberPage.locator('[data-feedback-list] li', { hasText: title });
  await expect(row).toBeVisible();
  await expect(row).toContainText('Bug');
  await expect(row).toContainText('Blocker');
  await expect(row).toContainText('by user1');

  await row.getByRole('button', { name: title, exact: true }).click();
  const dialog = memberPage.locator('[data-feedback-dialog]');
  await expect(dialog.locator('[data-dialog-badges]')).toContainText('Blocker');
  const image = dialog.locator('[data-dialog-attachment-list] img').first();
  await expect(image).toBeVisible();
  await expect.poll(() => image.evaluate((node) => node.naturalWidth)).toBeGreaterThan(0);
  await expect(dialog.locator('[data-dialog-attachment-list]')).toContainText('shot.png');
  const attachmentSrc = await image.getAttribute('src');
  const reportId = new URL(memberPage.url()).searchParams.get('feedback');
  expect(attachmentSrc).toContain(`/feedback/reports/${reportId}/attachments/`);
  await dialog.getByRole('button', { name: 'Close' }).click();

  // The server refuses a screenshot on a suggestion and a bug without a severity.
  const suggestionWithShot = await memberPage.request.post('https://talos-cloud.local/feedback/reports', {
    headers: FROM_PAGE,
    multipart: {
      type: 'suggestion',
      title: `E2E bad ${stamp}`,
      description: 'A suggestion cannot carry a screenshot.',
      screenshot: { name: 'shot.png', mimeType: 'image/png', buffer: PNG },
    },
    failOnStatusCode: false,
  });
  expect(suggestionWithShot.status()).toBe(400);
  const bugWithoutSeverity = await memberPage.request.post('https://talos-cloud.local/feedback/reports', {
    headers: FROM_PAGE,
    multipart: {
      type: 'bug',
      title: `E2E bad ${stamp}`,
      description: 'A bug needs a severity.',
    },
    failOnStatusCode: false,
  });
  expect(bugWithoutSeverity.status()).toBe(400);
  expect((await bugWithoutSeverity.json()).field).toBe('severity');
  const notAnImage = await memberPage.request.post('https://talos-cloud.local/feedback/reports', {
    headers: FROM_PAGE,
    multipart: {
      type: 'bug',
      title: `E2E bad ${stamp}`,
      description: 'This upload is not an image.',
      severity: 'minor',
      screenshot: { name: 'notes.txt', mimeType: 'text/plain', buffer: Buffer.from('plain text') },
    },
    failOnStatusCode: false,
  });
  expect(notAnImage.status()).toBe(400);

  // A bug report may omit screenshots: an unselected file input is not an upload.
  const noShotTitle = `E2E bug no shot ${stamp}`;
  await memberPage.locator('#feedback-type').selectOption('bug');
  await memberPage.locator('#feedback-title').fill(noShotTitle);
  await memberPage.locator('#feedback-description').fill('No screenshot attached.');
  await memberPage.locator('#feedback-severity').selectOption('minor');
  await memberPage.getByRole('button', { name: 'Send feedback' }).click();
  const noShotRow = memberPage.locator('[data-feedback-list] li', { hasText: noShotTitle });
  await expect(noShotRow).toBeVisible();
  await expect(noShotRow).toContainText('Minor');
  await expect(memberPage.locator('[data-feedback-error]')).toBeHidden();

  // Another member reads the report but cannot comment or change its status.
  const otherContext = await browser.newContext({ ignoreHTTPSErrors: true });
  const otherPage = await otherContext.newPage();
  await signInAtPortal(otherPage, other);
  await otherPage.goto('https://talos-cloud.local/feedback');
  const otherRow = otherPage.locator('[data-feedback-list] li', { hasText: title });
  await expect(otherRow).toBeVisible();
  await otherRow.getByRole('button', { name: title, exact: true }).click();
  const otherDialog = otherPage.locator('[data-feedback-dialog]');
  await expect(otherDialog.locator('[data-dialog-title]')).toHaveText(title);
  await expect(otherDialog.locator('[data-comment-form]')).toBeHidden();
  await expect(otherDialog.locator('[data-comment-hint]')).toBeVisible();
  await expect(otherDialog.locator('[data-admin-area]')).toBeHidden();

  const refusedComment = await otherPage.request.post(
    `https://talos-cloud.local/feedback/reports/${reportId}/comments`,
    {
      headers: FROM_PAGE,
      form: { body: 'Not my thread.' },
      failOnStatusCode: false,
    },
  );
  expect(refusedComment.status()).toBe(403);
  const refusedStatus = await otherPage.request.post(
    `https://talos-cloud.local/feedback/reports/${reportId}/status`,
    {
      headers: FROM_PAGE,
      form: { status: 'done' },
      failOnStatusCode: false,
    },
  );
  expect(refusedStatus.status()).toBe(403);
  const detail = await otherPage.request.get(`https://talos-cloud.local/feedback/reports/${reportId}`);
  expect(detail.status()).toBe(200);
  expect((await detail.json()).mine).toBe(false);
  await otherContext.close();

  // The admin replies on the bug report and the author is mailed a bug-report subject.
  const adminContext = await browser.newContext({ ignoreHTTPSErrors: true });
  const adminPage = await adminContext.newPage();
  await signInAtPortal(adminPage, admin);
  await adminPage.goto('https://talos-cloud.local/feedback');
  await adminPage
    .locator('[data-feedback-list] li', { hasText: title })
    .getByRole('button', { name: title, exact: true })
    .click();
  const adminDialog = adminPage.locator('[data-feedback-dialog]');
  await expect(adminDialog.locator('[data-dialog-badges]')).toContainText('Bug');
  await expect(adminDialog.locator('[data-dialog-attachments]')).toBeVisible();

  // The bug report mail used the BUG prefix and named the severity.
  const bugReportMail = await waitForMessage(adminPage.request, {
    to: admin.username,
    subject: `[BUG] New report: ${title}`,
    since,
  });
  expect(await messageText(adminPage.request, bugReportMail.id)).toContain('Severity: blocker');

  await adminDialog.locator('#feedback-comment').fill(`Looking into the upload failure ${stamp}.`);
  await adminDialog.getByRole('button', { name: 'Post comment' }).click();
  await expect(adminDialog.locator('[data-dialog-thread]')).toContainText(
    `Looking into the upload failure ${stamp}.`,
  );
  const bugReply = await waitForMessage(adminPage.request, {
    to: member.username,
    subject: 'Your bug report has a new reply - Talos Cloud',
    since,
  });
  expect(await messageText(adminPage.request, bugReply.id)).toContain(
    `Looking into the upload failure ${stamp}.`,
  );

  await adminContext.close();
  await memberContext.close();
});

test('the feedback API refuses a signed-out request', async ({ request }) => {
  // The page itself is served to anyone; it shows the sign-in notice.
  const page = await request.get('https://talos-cloud.local/feedback', { failOnStatusCode: false });
  expect(page.status()).toBe(200);
  expect(await page.text()).toContain('data-feedback-page');

  const list = await request.get('https://talos-cloud.local/feedback/reports', { failOnStatusCode: false });
  expect(list.status()).toBe(401);

  const detail = await request.get(
    'https://talos-cloud.local/feedback/reports/0193a5c4-7b1e-7c2a-8f00-1234567890ab',
    { failOnStatusCode: false },
  );
  expect(detail.status()).toBe(401);

  const create = await request.post('https://talos-cloud.local/feedback/reports', {
    headers: FROM_PAGE,
    multipart: { type: 'suggestion', title: 'Anonymous', description: 'Not signed in.' },
    failOnStatusCode: false,
  });
  expect(create.status()).toBe(401);

  const comment = await request.post(
    'https://talos-cloud.local/feedback/reports/0193a5c4-7b1e-7c2a-8f00-1234567890ab/comments',
    { headers: FROM_PAGE, form: { body: 'Anonymous' }, failOnStatusCode: false },
  );
  expect(comment.status()).toBe(401);

  const attachment = await request.get(
    'https://talos-cloud.local/feedback/reports/0193a5c4-7b1e-7c2a-8f00-1234567890ab/attachments/0193a5c4-7b1e-7c2a-8f00-abcdef123456',
    { failOnStatusCode: false },
  );
  expect(attachment.status()).toBe(401);
});
