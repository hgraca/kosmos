const { test, expect } = require('@playwright/test');

function normalizeIssues(sectionName, itemName, item) {
  const issues = [];

  if (!item || typeof item !== 'object') {
    return issues;
  }

  if (item.status === 'disabled') {
    issues.push(`${sectionName}/${itemName}: disabled`);
  }

  if (item.error) {
    const errorValue = Array.isArray(item.error) ? item.error.join(' | ') : String(item.error);
    issues.push(`${sectionName}/${itemName}: ${errorValue}`);
  }

  if (item.errors) {
    const errorValue = Array.isArray(item.errors) ? item.errors.join(' | ') : String(item.errors);
    issues.push(`${sectionName}/${itemName}: ${errorValue}`);
  }

  return issues;
}

test('Traefik raw API reports no routing errors', async ({ request }) => {
  const response = await request.get('https://traefik.kosmos.local/api/rawdata', {
    failOnStatusCode: false,
  });

  expect(response.status()).toBe(200);
  const rawData = await response.json();

  const sections = ['routers', 'middlewares', 'services'];
  const issues = [];

  for (const section of sections) {
    const entries = rawData[section] || {};
    for (const [name, item] of Object.entries(entries)) {
      issues.push(...normalizeIssues(section, name, item));
    }
  }

  expect(issues, `Traefik API returned errors:\n${issues.join('\n')}`).toEqual([]);
});
