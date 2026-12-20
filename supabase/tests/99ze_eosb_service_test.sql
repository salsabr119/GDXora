-- End of service (0052): the service length on the calendar (start → the day after the last working day),
-- the award (art. 84 / 85) at the five-year and resignation boundaries, and the expiring-documents alert links.
-- The same cases are in tests/payroll.test.js — JS and SQL must agree.
\set QUIET on
set client_min_messages = warning;
reset role;

-- service length
select t.ok((select (years, months, days) = (5, 0, 0) from eosb_service('2021-12-14', '2026-12-13')), 'last day 2026-12-13 → exactly 5 years');
select t.ok((select (years, months, days) = (5, 0, 1) from eosb_service('2021-12-14', '2026-12-14')), 'last day 2026-12-14 → 5 years 0 months 1 day');
select t.ok((select (years, months, days) = (4, 11, 29) from eosb_service('2021-12-14', '2026-12-12')), 'a day before five years → 4 y 11 m 29 d');
select t.ok((select (years, months, days) = (1, 0, 0) from eosb_service('2020-02-29', '2021-02-27')), 'leap-day start: anniversary on 28 Feb');
select t.ok((select (years, months, days) = (0, 1, 0) from eosb_service('2021-01-31', '2021-02-27')), 'month-end anniversary clamps to the last day');
select t.ok((select (years, months, days, total_days) = (0, 0, 0, 0) from eosb_service('2024-01-10', '2024-01-01')), 'last day before the start → nothing');
select t.ok((select years = 7 and months = 6 and days = 0 from eosb_service('2017-01-01', '2024-06-30')), '7.5 years');

-- the analyst's case and the five-year boundary (wage 6,000, employer termination)
select t.ok(eosb_amount(6000, '2021-12-14', '2026-12-13', 'employer_termination') = 15000, 'exactly five years = 15,000');
select t.ok(eosb_amount(6000, '2021-12-14', '2026-12-14', 'employer_termination') = 15016.44, '5 y 1 d = 15,016.44 (the day after five years at a full month)');
select t.ok(eosb_amount(6000, '2021-12-14', '2026-12-12', 'employer_termination') = round((4 + 11/12.0 + 29/365.0) * 6000 / 2, 2), 'a day before five years');
select t.ok(eosb_amount(6000, '2016-12-14', '2024-06-13', 'employer_termination') = 30000, '7.5 years = 2.5 + 2.5 months = 30,000');
-- leap-year span: 2020-01-01 → 2023-12-31 is 4 calendar years although it has 1461 days
select t.ok(eosb_amount(6000, '2020-01-01', '2023-12-31', 'employer_termination') = 12000, 'leap-year span: 4 years = 12,000');

-- resignation boundaries (wage 6,000)
select t.ok(eosb_amount(6000, '2020-01-01', '2021-12-30', 'resignation') = 0, 'resignation a day before 2 years → nothing');
select t.ok(eosb_amount(6000, '2020-01-01', '2021-12-31', 'resignation') = 2000, 'resignation at exactly 2 years → ⅓ of 6,000');
select t.ok(eosb_amount(6000, '2020-01-01', '2022-01-01', 'resignation') = round((2 + 1/365.0) * 3000 / 3, 2), 'resignation a day after 2 years → ⅓');
select t.ok(eosb_amount(6000, '2020-01-01', '2024-12-30', 'resignation') = round((4 + 11/12.0 + 30/365.0) * 3000 / 3, 2), 'resignation a day before 5 years → ⅓');
select t.ok(eosb_amount(6000, '2020-01-01', '2024-12-31', 'resignation') = 10000, 'resignation at exactly 5 years → ⅔ of 15,000');
select t.ok(eosb_amount(6000, '2020-01-01', '2025-01-01', 'resignation') = round((15000 + 6000/365.0) * 2 / 3, 2), 'resignation a day after 5 years → ⅔');
select t.ok(eosb_amount(6000, '2010-01-01', '2019-12-30', 'resignation') = round((15000 + (4 + 11/12.0 + 30/365.0) * 6000) * 2 / 3, 2), 'resignation a day before 10 years → ⅔');
select t.ok(eosb_amount(6000, '2010-01-01', '2019-12-31', 'resignation') = 45000, 'resignation at exactly 10 years → full 45,000');
select t.ok(eosb_amount(6000, '2010-01-01', '2020-01-01', 'resignation') = round(45000 + 6000/365.0, 2), 'resignation a day after 10 years → full');
select t.ok(eosb_amount(6000, '2015-01-01', '2016-11-25', 'resignation') = 0, 'resignation at 1.9 years → nothing');
select t.ok(eosb_amount(6000, '2015-01-01', '2017-12-31', 'resignation') = 3000, 'resignation at 3 years → ⅓ of 9,000');
select t.ok(eosb_amount(6000, '2005-01-01', '2016-12-31', 'resignation') = 57000, 'resignation at 12 years → full 57,000');
select t.ok(eosb_amount(6000, '2005-01-01', '2016-12-31', 'article_80') = 0, 'article 80 → nothing');

\echo '  ✓ end of service: calendar service length (5-year, leap-year, month-end), art. 84 award and art. 85 resignation boundaries'
