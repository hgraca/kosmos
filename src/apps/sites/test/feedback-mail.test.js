const test = require('node:test');
const assert = require('node:assert/strict');

const {
  feedbackLink,
  feedbackAdminEmail,
  feedbackAuthorEmail,
  escapeHtml,
} = require('../feedback-mail');

const ID = '0193a5c4-7b1e-7c2a-8f00-1234567890ab';

const suggestion = {
  id: ID,
  type: 'suggestion',
  author: 'user1',
  title: 'Add a status page',
  description: 'One page that says whether each app is up.',
  status: 'new',
  severity: null,
  created_at: '2026-01-01T00:00:00.000Z',
};

const bug = {
  ...suggestion,
  type: 'bug',
  title: 'Upload fails',
  description: 'Saving a file fails with a 500.',
  status: 'approved',
  severity: 'major',
};

test('the link opens the report on the feedback page', () => {
  assert.equal(
    feedbackLink('https://talos-cloud.local', ID),
    `https://talos-cloud.local/feedback?feedback=${ID}`,
  );
  assert.equal(
    feedbackLink('https://talos-cloud.local/', ID),
    `https://talos-cloud.local/feedback?feedback=${ID}`,
    'a trailing slash on the site must not double up',
  );
});

test('the admin is told of a new suggestion with the SUGGESTION prefix', () => {
  const mail = feedbackAdminEmail({ feedback: suggestion, siteUrl: 'https://talos-cloud.local' });
  assert.equal(mail.subject, '[SUGGESTION] New report: Add a status page');
  assert.match(mail.text, /Add a status page/);
  assert.match(mail.text, /One page that says whether each app is up\./);
  assert.match(mail.text, /Author: user1/);
  assert.match(mail.text, /Type: Suggestion/);
  assert.match(mail.text, /Status: new/);
  assert.match(mail.text, new RegExp(`https://talos-cloud\\.local/feedback\\?feedback=${ID}`));
  assert.equal(mail.html.includes(`https://talos-cloud.local/feedback?feedback=${ID}`), true);
  assert.doesNotMatch(mail.text, /Severity:/, 'a suggestion carries no severity');
  assert.doesNotMatch(mail.text, /New comment/);
});

test('a new bug report carries the BUG prefix and its severity', () => {
  const mail = feedbackAdminEmail({ feedback: bug, siteUrl: 'https://talos-cloud.local' });
  assert.equal(mail.subject, '[BUG] New report: Upload fails');
  assert.match(mail.text, /Type: Bug report/);
  assert.match(mail.text, /Severity: major/);
  assert.match(mail.html, /Severity/);
  assert.match(mail.html, /major/);
});

test('a member comment on a report is a prefixed admin mail with the comment', () => {
  const mail = feedbackAdminEmail({
    feedback: suggestion,
    comment: { author: 'user1', body: 'Extra detail from the author.' },
    siteUrl: 'https://talos-cloud.local',
  });
  assert.equal(mail.subject, '[SUGGESTION] New comment: Add a status page');
  assert.match(mail.text, /Extra detail from the author\./);
  assert.match(mail.text, /New comment from user1/);
  assert.match(mail.html, /Extra detail from the author\./);
});

test('the author is told of a reply without the admin prefix', () => {
  const reply = feedbackAuthorEmail({
    feedback: suggestion,
    kind: 'reply',
    comment: { author: 'talos-cloud-admin', body: 'We will look at it.' },
    siteUrl: 'https://talos-cloud.local',
  });
  assert.equal(reply.subject, 'Your suggestion has a new reply - Talos Cloud');
  assert.doesNotMatch(reply.subject, /^\[/);
  assert.match(reply.text, /We will look at it\./);
  assert.match(reply.text, /talos-cloud-admin/);
  assert.match(reply.text, new RegExp(`/feedback\\?feedback=${ID}`));
  assert.match(reply.html, /We will look at it\./);

  const bugReply = feedbackAuthorEmail({
    feedback: bug,
    kind: 'reply',
    comment: { author: 'talos-cloud-admin', body: 'Fixed soon.' },
    siteUrl: 'https://talos-cloud.local',
  });
  assert.equal(bugReply.subject, 'Your bug report has a new reply - Talos Cloud');
});

test('the author is told of a status change without the admin prefix', () => {
  const mail = feedbackAuthorEmail({
    feedback: bug,
    kind: 'status',
    siteUrl: 'https://talos-cloud.local',
  });
  assert.equal(mail.subject, 'Your bug report is now approved - Talos Cloud');
  assert.match(mail.text, /Status: approved/);
  assert.match(mail.html, /approved/);
});

test('the mail names the screenshots without carrying their bytes', () => {
  const mail = feedbackAdminEmail({
    feedback: bug,
    attachments: [{ filename: 'shot.png' }, { filename: 'second.jpg' }],
    siteUrl: 'https://talos-cloud.local',
  });
  assert.match(mail.text, /shot\.png/);
  assert.match(mail.text, /second\.jpg/);
  assert.match(mail.html, /shot\.png/);
});

test('member text is escaped in the html and kept verbatim in the text body', () => {
  const hostile = {
    ...suggestion,
    title: '<script>alert(1)</script> & "friends"',
    description: '<img src=x onerror=alert(1)>',
  };
  const mail = feedbackAdminEmail({ feedback: hostile, siteUrl: 'https://talos-cloud.local' });
  assert.equal(mail.text.includes('<script>alert(1)</script>'), true);
  assert.equal(mail.html.includes('<script>alert(1)</script>'), false);
  assert.equal(mail.html.includes('&lt;script&gt;alert(1)&lt;/script&gt;'), true);
  assert.equal(mail.html.includes('<img src=x'), false);
  assert.equal(escapeHtml('<a href="x">&\'</a>'), '&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;');
});
