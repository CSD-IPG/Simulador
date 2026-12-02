export function summarizeStaff(members, tracking, today) {
 const people = new Map();
 function person(email, role = 'Histórico') {
  if (!people.has(email)) {
   people.set(email, { email, role, cases: [], interventions: [], attended: new Set() });
  }
  return people.get(email);
 }

 for (const member of members) person(member.email, member.role);
 for (const [rut, record] of Object.entries(tracking)) {
  const latest = record.events[0];
  for (const event of record.events) {
   const author = person(event.author);
   author.interventions.push({ rut, record, event });
   author.attended.add(rut);
  }

  if (!record.active || record.closed) continue;
  const responsible = record.assignee || '';
  for (const email of new Set([responsible, record.supervisor].filter(email => email != null))) {
   if (!email && responsible) continue;
   const scope = email === responsible ? 'Responsable' : 'Supervisión';
   person(email, email ? 'Histórico' : 'Sin responsable').cases.push({
    rut, record, scope,
    untouched: !latest,
    referred: latest?.outcome === 'Derivado',
    overdue: Boolean(record.due && record.due < today)
   });
  }
 }

 for (const row of people.values()) {
  row.interventions.sort((a, b) => Date.parse(b.event.created_at) - Date.parse(a.event.created_at));
  row.cases.sort((a, b) =>
   Number(b.overdue) - Number(a.overdue) || (a.record.due || '9999').localeCompare(b.record.due || '9999'));
 }
 return [...people.values()].sort((a, b) =>
  Number(!a.email) - Number(!b.email) || a.role.localeCompare(b.role, 'es') || a.email.localeCompare(b.email, 'es'));
}
