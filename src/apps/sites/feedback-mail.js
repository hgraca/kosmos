// The mails the feedback board sends: a report or a comment to the platform
// admin, and a reply or status change to the member who wrote it. The palette
// is the tester mail's, spelled out in hex for mail clients that cannot parse
// the design system's oklch values.
const { SLATE, SANS, MONO } = require('./tester');

function escapeHtml(value) {
  return String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function typeLabel(type) {
  return type === 'bug' ? 'Bug report' : 'Suggestion';
}

function typePrefix(type) {
  return type === 'bug' ? '[BUG]' : '[SUGGESTION]';
}

function typeNoun(type) {
  return type === 'bug' ? 'bug report' : 'suggestion';
}

function feedbackLink(siteUrl, id) {
  const base = String(siteUrl || `https://${require('./hosts').DEFAULT_DOMAIN}`).replace(/\/+$/, '');
  return `${base}/feedback?feedback=${encodeURIComponent(id)}`;
}

function detailRows(feedback, attachments) {
  const rows = [
    ['Type', typeLabel(feedback.type)],
    ['Status', feedback.status],
  ];
  if (feedback.type === 'bug') rows.push(['Severity', feedback.severity || '—']);
  rows.push(['Author', feedback.author]);
  if (attachments.length) {
    rows.push(['Screenshots', attachments.map((each) => each.filename).join(', ')]);
  }
  return rows;
}

function textBody({ intro, feedback, comment, commentLabel, link, attachments = [] }) {
  const lines = ['Hi,', '', intro, ''];
  for (const [label, value] of detailRows(feedback, attachments)) {
    lines.push(`${label}: ${value}`);
  }
  lines.push('', feedback.title, '', feedback.description);
  if (comment) lines.push('', `${commentLabel} ${comment.author}:`, '', comment.body);
  lines.push('', `Open the thread: ${link}`, '', 'Talos Cloud — The European Cloud SaaS');
  return lines.join('\n');
}

function htmlBody({ eyebrow, heading, intro, feedback, comment, commentLabel, link, attachments = [] }) {
  const rows = detailRows(feedback, attachments)
    .map(
      ([label, value]) => `
              <tr>
                <td style="padding:4px 12px 4px 0;font-family:${MONO};font-size:11px;letter-spacing:0.12em;text-transform:uppercase;color:${SLATE.muted};white-space:nowrap;vertical-align:top;">${escapeHtml(label)}</td>
                <td style="padding:4px 0;font-size:14px;line-height:1.5;color:${SLATE.foreground};">${escapeHtml(value)}</td>
              </tr>`,
    )
    .join('');
  const commentBlock = comment
    ? `
              <p style="margin:24px 0 8px;font-family:${MONO};font-size:11px;line-height:1.4;letter-spacing:0.16em;text-transform:uppercase;color:${SLATE.muted};">${escapeHtml(commentLabel)} ${escapeHtml(comment.author)}</p>
              <p style="margin:0 0 24px;font-size:15px;line-height:1.6;color:${SLATE.foreground};white-space:pre-wrap;">${escapeHtml(comment.body)}</p>`
    : '';
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escapeHtml(heading)}</title>
</head>
<body style="margin:0;padding:0;background:${SLATE.background};color:${SLATE.foreground};font-family:${SANS};-webkit-text-size-adjust:100%;">
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background:${SLATE.background};">
    <tr>
      <td align="center" style="padding:32px 16px;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:560px;background:${SLATE.raised};border:1px solid ${SLATE.border};border-radius:12px;overflow:hidden;">
          <tr>
            <td style="padding:20px 32px;background:${SLATE.surface};border-bottom:1px solid ${SLATE.border};">
              <span style="font-size:18px;font-weight:600;letter-spacing:-0.01em;color:${SLATE.foreground};">Talos Cloud</span>
              <span style="font-family:${MONO};font-size:11px;letter-spacing:0.16em;text-transform:uppercase;color:${SLATE.muted};margin-left:12px;">feedback</span>
            </td>
          </tr>
          <tr>
            <td style="padding:32px;">
              <p style="margin:0 0 8px;font-family:${MONO};font-size:11px;line-height:1.4;letter-spacing:0.16em;text-transform:uppercase;color:${SLATE.primary};">${escapeHtml(eyebrow)}</p>
              <h1 style="margin:0 0 16px;font-size:24px;line-height:1.2;letter-spacing:-0.01em;color:${SLATE.foreground};">${escapeHtml(heading)}</h1>
              <p style="margin:0 0 20px;font-size:16px;line-height:1.6;color:${SLATE.foreground};">${escapeHtml(intro)}</p>
              <table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:0 0 20px;">${rows}
              </table>
              <p style="margin:0 0 8px;font-size:17px;font-weight:600;line-height:1.4;color:${SLATE.foreground};">${escapeHtml(feedback.title)}</p>
              <p style="margin:0 0 24px;font-size:15px;line-height:1.6;color:${SLATE.foreground};white-space:pre-wrap;">${escapeHtml(feedback.description)}</p>${commentBlock}
              <a href="${escapeHtml(link)}" style="display:inline-block;border-radius:6px;background:${SLATE.primary};padding:10px 16px;font-size:14px;font-weight:500;line-height:1.4;color:${SLATE.primaryForeground};text-decoration:none;">Open the thread</a>
            </td>
          </tr>
          <tr>
            <td style="padding:16px 32px;background:${SLATE.surface};border-top:1px solid ${SLATE.border};font-size:12px;line-height:1.5;color:${SLATE.muted};">Talos Cloud — The European Cloud SaaS. Built in Europe on free software.</td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>`;
}

function feedbackAdminEmail({ feedback, comment = null, attachments = [], siteUrl } = {}) {
  const link = feedbackLink(siteUrl, feedback.id);
  const subject = comment
    ? `${typePrefix(feedback.type)} New comment: ${feedback.title}`
    : `${typePrefix(feedback.type)} New report: ${feedback.title}`;
  const heading = comment ? 'New comment on a report' : `New ${typeNoun(feedback.type)}`;
  const eyebrow = typeLabel(feedback.type);
  const intro = comment
    ? `${comment.author} added a comment to "${feedback.title}".`
    : `${feedback.author} sent a ${typeNoun(feedback.type)}: "${feedback.title}".`;
  const commentLabel = 'New comment from';
  return {
    subject,
    text: textBody({ intro, feedback, comment, commentLabel, link, attachments }),
    html: htmlBody({ eyebrow, heading, intro, feedback, comment, commentLabel, link, attachments }),
  };
}

function feedbackAuthorEmail({ feedback, kind, comment = null, attachments = [], siteUrl } = {}) {
  const link = feedbackLink(siteUrl, feedback.id);
  const noun = typeNoun(feedback.type);
  const subject =
    kind === 'status'
      ? `Your ${noun} is now ${feedback.status} - Talos Cloud`
      : `Your ${noun} has a new reply - Talos Cloud`;
  const heading =
    kind === 'status' ? `Your ${noun} is now ${feedback.status}` : `Your ${noun} has a new reply`;
  const eyebrow = typeLabel(feedback.type);
  const intro =
    kind === 'status'
      ? `The Talos Cloud team set the status of your ${noun} to ${feedback.status}.`
      : `${comment ? comment.author : 'A Talos Cloud administrator'} replied to your ${noun}.`;
  const commentLabel = 'Reply from';
  return {
    subject,
    text: textBody({ intro, feedback, comment, commentLabel, link, attachments }),
    html: htmlBody({ eyebrow, heading, intro, feedback, comment, commentLabel, link, attachments }),
  };
}

module.exports = {
  escapeHtml,
  typeLabel,
  typePrefix,
  typeNoun,
  feedbackLink,
  feedbackAdminEmail,
  feedbackAuthorEmail,
};
