import assert from 'node:assert/strict';
import fs from 'node:fs';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
// A top-level declaration from index.html, up to its closing brace/semicolon.
function source(head) {
  const start = html.indexOf(head);
  assert.ok(start >= 0, `Missing in index.html: ${head}`);
  let depth = 0, seen = false;
  for (let i = start; i < html.length; i++) {
    const c = html[i];
    if (c === '{') { depth++; seen = true; } else if (c === '}') depth--;
    if (seen && depth === 0) return html.slice(start, i + 1 + (html[i + 1] === ';' ? 1 : 0));
  }
  throw new Error(`Unclosed: ${head}`);
}
const vehicles = Function(`${source('const DEFAULT_MASTERS')}; return DEFAULT_MASTERS.vehicles;`)();
const {bookingSid, inboxTime, inboxVehicle, bookingPaymentKind, BOOKING_TIME_FIELD} = Function(`
  const pad = n => String(n).padStart(2, '0');
  const inboxBlank = v => v == null || !String(v).trim() || /^\\?+$|\\?\\?\\?/.test(String(v).trim());
  ${source('function bookingSid(')}
  ${source('function inboxTime(')}
  ${source('function inboxVehicle(')}
  ${source('function bookingPaymentKind(')}
  ${source('const BOOKING_TIME_FIELD=')}
  return {bookingSid, inboxTime, inboxVehicle, bookingPaymentKind, BOOKING_TIME_FIELD};`)();

// Service ID — every Booking No form seen in the live data.
for (const [no, sid] of [
  ['P60928_0019H', '0928_0019'], ['K60928_1033AL', '0928_1033'], ['A60926_2329H', '0926_2329'],
  ['P60927_1355', '0927_1355'], ['PA0925_2201', '0925_2201'], ['BC60925-1005', '0925_1005'],
  ['CN60925-2201', '0925_2201'], ['HL60926-2024', '0926_2024'], ['', ''], ['P61399_0019H', ''], ['hello', '']
]) assert.equal(bookingSid(no), sid, `Service ID for ${JSON.stringify(no)}`);

// Start time — the time-field values seen in the live data.
for (const [text, time] of [
  ['VN306 . Bắt đầu: 8:00', '08:00'], ['63PSGM-11:30 sáng', '11:30'], ['OZ 0731 (19:25 pm)', '19:25'],
  ['Giờ vịnh: 09:20 AM', '09:20'], ['AC 3 (starting at 14:55 PM ngày 21/09 tại Narita Terminal)', '14:55'],
  ['KE402 (07:10AM arrival)', '07:10'], ['7:15 chiều', '19:15'], ['12:30 AM', '00:30'], ['오후 3:00', '15:00'],
  ['리드컴 44 John St, Lidcombe', ''], ['2-chōme-23-44 Hyakunchō', ''], ['???', ''], ['', ''], ['25:00', '']
]) assert.equal(inboxTime(text), time, `Time from ${JSON.stringify(text)}`);
assert.equal(BOOKING_TIME_FIELD.AP, 'flight');
assert.equal(BOOKING_TIME_FIELD.TT, undefined, 'Tour hours are a duration, not a start time');

// Vehicle — the car-type values seen in the live data.
const car = t => inboxVehicle(t, vehicles)?.name ?? null;
for (const [text, name] of [
  ['Xe 5c', '세단'], ['5 chỗ', '세단'], ['세단', '세단'], ['Xe 7 chỗ', '7인승 SUV'], ['8 chỗ ', '8인승 미니밴'],
  ['Xe Alphard / Vellfire 7 chỗ', '7인승 SUV'], ['7-seater SUV', '7인승 SUV'], ['7인승 SUV', '7인승 SUV'],
  ['2 cái vali', null], ['Xe phục vụ đoàn 7 người + hành lý.', null], ['???', null], ['Xe 11 chỗ', null]
]) assert.equal(car(text), name, `Vehicle from ${JSON.stringify(text)}`);

// The import uses all three.
assert.match(html, /const sid=bookingSid\(no\); if\(sid\) seed\.serviceId=sid;/);
assert.match(html, /inboxTime\(f\[BOOKING_TIME_FIELD\[st\.svc\]\]\)/);
assert.match(html, /v=inboxVehicle\(ct,Store\.masters\.vehicles\)/);

// Payment fields beyond the 4 core boxes: Agency Fee (Booking's original hardcoded box)
// lands in seed.extra.agency_fee, and any admin-added field (calendar.payment_field_defs,
// read into Store.paymentFieldDefs) lands in seed.extra[key] via f['paycustom_'+key] —
// with no Calendar code change needed per new field.
assert.match(html, /seed\.extra=seed\.extra\|\|\{\}\)\.agency_fee=\{amount:ag\.amount/,
  'Agency Fee (payAgencyFee) must map into seed.extra.agency_fee');
assert.match(html, /f\['paycustom_'\+d\.key\]/,
  'Dynamic payment field defs must be read from f.paycustom_<key>');
assert.match(html, /fetchPaymentFieldDefs/,
  'Calendar must load the shared payment_field_defs table (Store.paymentFieldDefs)');

// Booking's four payment choices must select four distinct Calendar row layouts.
for (const [value, kind] of [
  ['Pay1) Full Prepay (incl. agency fee)', 'pay1'],
  ['Pay2) Deposit + Local Cash', 'pay2'],
  ['Pay3) Deposit + Local (incl. fee)', 'pay3'],
  ['Pay4) Local Cash only (incl. fee)', 'pay4'],
  ['결제1) 전액사전결제', 'pay1'], ['결제2) 예약금+현지금', 'pay2'],
  ['결제3) 예약금+현지금 (부킹피포함)', 'pay3'], ['결제4) 전액현지금 (부킹피 포함)', 'pay4']
]) assert.equal(bookingPaymentKind(value), kind, `Payment layout for ${value}`);
assert.match(html, /seed\.bookingPaymentMode=String\(f\.payment\)/,
  'Booking payment type must be preserved');
assert.match(html, /seed\.paymentPlatform=String\(f\.payPlatform\)/,
  'Booking payment platform must be preserved');
assert.match(html, /seed\.payNaverCur=depCur/,
  'Booking deposit currency must be preserved');

console.log('Booking import checks passed (Service ID, start time, vehicle, payment fields).');
