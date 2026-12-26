// Turning provider records into the open interchange formats the destination
// stores: iCalendar events and vCard contacts.

function icsText(value) {
  return String(value ?? '')
    .replace(/\\/g, '\\\\')
    .replace(/;/g, '\\;')
    .replace(/,/g, '\\,')
    .replace(/\r?\n/g, '\\n');
}

function icsFold(line) {
  const out = [];
  let rest = line;
  while (rest.length > 74) {
    out.push(rest.slice(0, 74));
    rest = ` ${rest.slice(74)}`;
  }
  out.push(rest);
  return out.join('\r\n');
}

function icsStamp(value, fallback) {
  if (!value) return fallback;
  const date = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(date.getTime())) return fallback;
  return date.toISOString().replace(/[-:]/g, '').replace(/\.\d{3}Z$/, 'Z');
}

// One VEVENT per event, which the destination imports into the default
// calendar: the source's own event data, no provider-specific fields.
function icsFromEvent({ uid, summary, description, location, start, end, allDay, attendees, url, organizer, recurrenceLines } = {}) {
  const stamp = icsStamp(new Date(), '19700101T000000Z');
  const lines = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Talos Cloud//Import//EN',
    'CALSCALE:GREGORIAN',
    'BEGIN:VEVENT',
    `UID:${String(uid || `${stamp}-${Math.random().toString(36).slice(2)}`)}`,
    `DTSTAMP:${stamp}`,
  ];
  if (start) {
    if (allDay) {
      const day = icsStamp(start, stamp).slice(0, 8);
      lines.push(`DTSTART;VALUE=DATE:${day}`);
      if (end) lines.push(`DTEND;VALUE=DATE:${icsStamp(end, stamp).slice(0, 8)}`);
    } else {
      lines.push(`DTSTART:${icsStamp(start, stamp)}`);
      if (end) lines.push(`DTEND:${icsStamp(end, stamp)}`);
    }
  }
  for (const rule of recurrenceLines || []) {
    for (const part of String(rule || '').split(/\r?\n/)) {
      const line = part.trim();
      if (line && /^[A-Z]+[;:]/.test(line)) lines.push(line);
    }
  }
  if (summary) lines.push(`SUMMARY:${icsText(summary)}`);
  if (description) lines.push(`DESCRIPTION:${icsText(description)}`);
  if (location) lines.push(`LOCATION:${icsText(location)}`);
  if (url) lines.push(`URL:${icsText(url)}`);
  if (organizer && organizer.email) {
    const cn = organizer.name ? `;CN=${icsText(organizer.name)}` : '';
    lines.push(`ORGANIZER${cn}:mailto:${organizer.email}`);
  }
  for (const attendee of attendees || []) {
    if (!attendee || !attendee.email) continue;
    const cn = attendee.name ? `;CN=${icsText(attendee.name)}` : '';
    lines.push(`ATTENDEE${cn}:mailto:${attendee.email}`);
  }
  lines.push('END:VEVENT', 'END:VCALENDAR');
  return lines.map(icsFold).join('\r\n') + '\r\n';
}

function vcardText(value) {
  return String(value ?? '')
    .replace(/\\/g, '\\\\')
    .replace(/;/g, '\\;')
    .replace(/,/g, '\\,')
    .replace(/\r?\n/g, '\\n');
}

function vcardFromContact({ uid, name, emails = [], phones = [], org } = {}) {
  const lines = [
    'BEGIN:VCARD',
    'VERSION:3.0',
    `UID:${String(uid || `${Date.now()}-${Math.random().toString(36).slice(2)}`)}`,
    `FN:${vcardText(name || (emails[0] ? emails[0].value || emails[0] : '') || 'Unnamed')}`,
  ];
  const [first, ...rest] = String(name || '').split(/\s+/);
  if (first) lines.push(`N:${vcardText(rest.join(' '))};${vcardText(first)};;;`);
  for (const email of emails) {
    const value = typeof email === 'string' ? email : email && email.value ? email.value : '';
    if (!value) continue;
    const type = typeof email === 'object' && email.type ? `;TYPE=${String(email.type).toUpperCase()}` : '';
    lines.push(`EMAIL${type}:${vcardText(value)}`);
  }
  for (const phone of phones) {
    const value = typeof phone === 'string' ? phone : phone && phone.value ? phone.value : '';
    if (!value) continue;
    const type = typeof phone === 'object' && phone.type ? `;TYPE=${String(phone.type).toUpperCase()}` : '';
    lines.push(`TEL${type}:${vcardText(value)}`);
  }
  if (org) lines.push(`ORG:${vcardText(org)}`);
  lines.push('END:VCARD');
  return lines.join('\r\n') + '\r\n';
}

// The source record's own stable identifier (iCalendar VEVENT UID, vCard UID),
// used as the destination resource name so a reordered listing never
// overwrites a different record.
function uidOf(text) {
  const match = /^UID:(.+)$/m.exec(String(text || ''));
  return match ? match[1].trim() : '';
}

// Reads a response body while enforcing a byte cap as the bytes arrive, so a
// large download never has to be buffered whole before the limit is enforced.
async function readLimitedBody(answer, maxBytes = 0) {
  if (!answer || typeof answer.body?.getReader !== 'function') {
    const buffer = Buffer.from(await answer.arrayBuffer());
    if (maxBytes > 0 && buffer.length > maxBytes) throw new Error('file too large');
    return buffer;
  }
  const reader = answer.body.getReader();
  const chunks = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (maxBytes > 0 && total > maxBytes) {
      try {
        await reader.cancel();
      } catch {
        // The stream is being abandoned either way.
      }
      throw new Error('file too large');
    }
    chunks.push(Buffer.from(value));
  }
  return Buffer.concat(chunks);
}

module.exports = { icsText, icsFromEvent, vcardText, vcardFromContact, readLimitedBody, uidOf };
