import assert from 'node:assert/strict';
import fs from 'node:fs';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const start = html.indexOf('function money(a,c)');
const end = html.indexOf('const REQ_COLS=', start);
assert.ok(start >= 0 && end > start, 'Could not find the summary formatter source');

const summarySource = html.slice(start, end);
const makeSummaries = new Function('deps', `
  const {calc, can, isVndPrepay, mText, nf, parseD, paxTotalLabel, regionText, sidFull} = deps;
  ${summarySource}
  return {summaryCustomer, summaryDriver, summaryLanguage};
`);

const translatedValues = {
  serviceTypes: {
    '공항픽업': {ko: '공항픽업', en: 'Airport pickup', vi: 'Đón sân bay'}
  },
  vehicles: {
    '세단': {ko: '세단', en: 'Sedan', vi: 'Sedan'}
  },
  paymentMethods: {
    '기사님께 전달': {ko: '기사님께 전달', en: 'Cash to driver', vi: 'Tiền mặt cho tài xế'}
  }
};
const deps = {
  calc: (b) => ({dvA: b.driverAmount, bkA: b.bookingAmount}),
  can: () => true,
  isVndPrepay: () => false,
  mText: (kind, value, lang) => translatedValues[kind]?.[value]?.[lang] || value || '',
  nf: (value) => Number(value || 0).toLocaleString('en-US'),
  parseD: (value) => new Date(`${value}T00:00:00`),
  paxTotalLabel: (n, lang) => lang === 'ko' ? `총 ${n}인` : lang === 'vi' ? `Tổng ${n} khách` : `Total ${n} pax`,
  regionText: (value) => value || '',
  sidFull: (b) => `${b.serviceId} ${b.quoterCode || '?'}${b.confirmerCode || '+'}`
};
const {summaryCustomer, summaryDriver, summaryLanguage} = makeSummaries(deps);

const booking = {
  bookingNo: 'P60928_0019H',
  serviceId: '0928_0326',
  quoterCode: 'P',
  confirmerCode: 'H',
  serviceType: '공항픽업',
  region: 'Narita',
  serviceDate: '2026-10-22',
  serviceTime: '08:00',
  flightNo: 'VN306',
  pickupPlace: 'Nhà ga Narita 1',
  dropoffPlace: '2-chōme-23-44 Hyakunchō - Thành phố Shinjuku, Tokyo 169-0073',
  paxTotal: 3,
  paxAdult: 2,
  paxChild: 1,
  paxInfant: 0,
  luggageNote: '2 cái vali lớn 23 kg và 2 cái vali cabin và 1 cái balo',
  paxName: 'Đặng Văn Anh',
  paxPhone: '+33647603685',
  paxWhatsapp: '+33647603685',
  paxKakao: '',
  vehicleType: '세단',
  vehicleCount: 1,
  localCurrency: 'JPY',
  localAmount: 13000,
  driverCurrency: 'JPY',
  driverAmount: 13000,
  bookingAmount: 0,
  naverAmount: 0,
  paymentMethod: '기사님께 전달',
  quotes: [],
  note: ''
};

const expected = {
  ko: ['## Narita 공항픽업 ##', '1. 날짜: 2026-10-22 (목)', '4. 픽업:', '5. 인원: 총 3인 (성인 2 / 아이 1)', 'C1. 승객 이름: Đặng Văn Anh 님'],
  en: ['## Narita Airport pickup ##', '1. Date: 2026-10-22 (Thu)', '4. Pickup:', '5. Passengers: Total 3 pax (Adult 2 / Child 1)', 'C1. Passenger name: Đặng Văn Anh'],
  vi: ['## Narita Đón sân bay ##', '1. Ngày: 2026-10-22 (T5)', '4. Điểm đón:', '5. Hành khách: Tổng 3 khách (Người lớn 2 / Trẻ em 1)', 'C1. Tên hành khách: Đặng Văn Anh']
};

for (const lang of ['ko', 'en', 'vi']) {
  const customer = summaryCustomer(booking, lang);
  const driver = summaryDriver(booking, lang);
  for (const line of expected[lang]) assert.ok(customer.includes(line), `${lang} customer summary missing: ${line}`);
  assert.ok(driver.includes(lang === 'ko' ? '구간:' : lang === 'vi' ? 'Lộ trình:' : 'Route:'));
  assert.ok(driver.includes(lang === 'ko' ? '승객:' : lang === 'vi' ? 'Hành khách:' : 'Passenger:'));
}

for (const lang of ['en', 'vi']) {
  const output = summaryCustomer(booking, lang) + '\n' + summaryDriver(booking, lang);
  assert.doesNotMatch(output, /공항픽업|픽업:|드랍:|승객:|연락:|짐:|차종|현지금|예약금/);
}

assert.equal(summaryLanguage({}), 'ko');
assert.equal(summaryLanguage({summaryLang: 'vi'}), 'vi');
assert.equal(summaryLanguage({driverSummaryLang: 'en'}, 'driver'), 'en');

const languageMapMatch = html.match(/const BOOKING_SUMMARY_LANG=\[[^\]]+\];\r?\n(?:\/\/.*\r?\n)?function bookingSummaryLang\(v\)\{.*\}/);
assert.ok(languageMapMatch, 'Booking language mapping is missing');
const bookingSummaryLang = Function(`${languageMapMatch[0]}; return bookingSummaryLang;`)();
for (const [input, expected] of [[undefined, 'ko'], [null, 'ko'], ['', 'ko'], [0, 'ko'], [1, 'en'], [2, 'vi'], ['2', 'vi'], [3, 'en'], [4, 'en'], [5, 'en']])
  assert.equal(bookingSummaryLang(input), expected, `Booking lang ${JSON.stringify(input)}`);
assert.match(html, /summaryLang:bookingSummaryLang\(st\.lang\)/);
assert.match(html, /driverSummaryLang:bookingSummaryLang\(st\.lang\), langSource:'booking'/);
assert.doesNotMatch(html, /delete upd\.summaryLang/, 'An update from Booking must bring Booking\'s language');

// Bookings from Booking: both summaries use Booking's language; the driver setting cannot mix it.
const imported = {langSource: 'booking', summaryLang: 'vi', driverSummaryLang: 'ko'};
assert.equal(summaryLanguage(imported), 'vi');
assert.equal(summaryLanguage(imported, 'driver'), 'vi');
assert.equal(summaryLanguage({sourceMode: 'Booking dashboard', summaryLang: 'en'}, 'driver'), 'en');
// Imported before languages were saved: the language of the booking's own text.
const oldImport = {sourceMode: 'Booking dashboard', ...booking};
assert.equal(summaryLanguage(oldImport), 'vi');
assert.equal(summaryLanguage(oldImport, 'driver'), 'vi');
assert.equal(summaryLanguage({sourceMode: 'Booking dashboard', pickupPlace: '인천공항 T1'}), 'ko');
assert.equal(summaryLanguage({sourceMode: 'Booking dashboard', pickupPlace: 'Narita Terminal 1'}), 'en');
// Calendar-made bookings keep their own per-summary choice, Korean by default.
assert.equal(summaryLanguage({driverSummaryLang: 'en', summaryLang: 'vi'}, 'driver'), 'en');
assert.equal(summaryLanguage({pickupPlace: 'Nhà ga Narita 1'}), 'ko');
const oldImportOutput = summaryCustomer(oldImport);
assert.match(oldImportOutput, /Điểm đón: Nhà ga Narita 1/);
assert.doesNotMatch(oldImportOutput, /픽업|드랍|짐|승객|님/);
assert.match(html, /backfillSummaryLangs\(\);/, 'Older imports must be backfilled after sign-in');

console.log('Summary language checks passed for P60928_0019H (ko/en/vi).');
