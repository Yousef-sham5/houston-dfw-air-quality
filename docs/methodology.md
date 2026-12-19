# Methodology

December 19, 2026 · Yousef Shamsaldeen

- **Phase 1** builds two cleaned datasets: national daily data (`1a`) and hourly pollutants for 16 case-study monitors (`1b`, `1c`).
- **Phase 2** counts how the national network changed and saves the case-study daily table in `2a` and explores it in `2b` (daily) and `2c` (hourly).
- **Phase 3** works the case-study ozone design values through EPA's rules in `3_design_values` and checks them against EPA's file.

Trends are not tested: five years is too short to separate a trend from year-to-year weather. Every column is read with an explicit type, and named assertions stop a script when an assumption fails.

## Daily data (1a)

The 25 daily files for 2021–2025 cover PM2.5 (88101, FRM/FEM only), ozone (44201), NO₂ (42602), SO₂ (42401) and CO (42101). Cleaning took them from 8,930,992 rows to **5,557,574**. Almost all of the 37.8% removed were repeat summaries of a monitor-day.

| Step | Rows removed |
|---|---|
| One averaging time per pollutant | 2,956,079 |
| Method codes (raw T640/T640X PM2.5 replaced by EPA's corrected codes, ozone method 901, blanks) | 315,860 |
| 75% completeness rule | 88,478 |
| Non-US sites, duplicate event rows, T640 firmware overlap, one out-of-range SO₂ value | 13,001 |

- **Kept as reported:** negative readings within method limits. Gaps are never imputed.
- **Daily metrics:** PM2.5 uses the 24-hour mean, ozone and CO the maximum 8-hour value, and NO₂ and SO₂ the maximum 1-hour value.
- **Events:** `events.csv` labels 22 events (Uri, Ida, Beryl, the 2025 Los Angeles fires, a 2025 dust storm and 17 smoke episodes) in 203 state or county rows. Smoke and dust rows were picked under a data rule, and fireworks windows are labelled for PM2.5. Labelled rows stay in the data.

| Sites active in all five years | Ozone | PM2.5 | NO₂ | SO₂ | CO |
|---|---|---|---|---|---|
| National | 964 | 769 | 312 | 301 | 135 |
| Houston (Harris County) | 17 | 4 | 8 | 4 | 1 |
| Dallas–Fort Worth (Dallas and Tarrant) | 6 | 3 | 4 | 0 | 0 |

The Harris County counts include Seabrook (ozone and NO₂), which no case-study group uses, so the groups below hold 16 ozone and 7 NO₂ sites.

## Hourly pollutants (1b, 1c)

**Site groups (figure 1B.1):**
- **Ship Channel:** Harris County sites within **7.5 km** of the 12 USACE land-cut channel sections. The cutoff falls between Deer Park #2 (6.94 km) and North Wayside (8.49 km).
- **Houston other:** the rest of Harris County, except Seabrook, next to the Bayport industrial district.
- **Transition band:** Houston other sites 7.5 to 15 km away, left out in one check.
- **Memo-list grouping:** an older grouping from TCEQ's 2024 air toxics memo, kept as a second check.

| Hourly picks | Ozone and NO₂ | SO₂ |
|---|---|---|
| Ship Channel | Deer Park #2, Houston East | Clinton, Deer Park #2, Park Place |
| Houston other | Harvard Street, Bayland Park | Croquet |
| Dallas–Fort Worth | Dallas Redbird, Grapevine Fairway | None |

**Import:** chunked reads of the hourly zips (79.4 million rows) keep these monitors, giving 661,545 rows (94.3% of possible hours), and rebuild all 27,747 daily maximums exactly. Times stay in local standard time, so a 7–9 am summer rush hour shows as hours 6–8. Wildfire hours, event hours, values below the detection limit and incomplete days are flagged and kept.

**Monitor changes** were checked against an unchanged neighbour and flagged, with their values kept as reported: Deer Park #2 moved on 2025-05-30 with no clear shift, and Harvard Street NO₂ changed method on 2024-04-22, after which its gap to Bayland Park dropped for a year.

## Case-study daily table (2a)

Collocated instruments are averaged per site-day (5,198,843 site-days nationwide). From 2021 to 2025 PM2.5 rows grew 23.6% and SO₂ and CO rows fell 17.9% and 17.8%, so levels use five-year sites (`national_network_change.csv`). The Harris, Dallas and Tarrant sites in a case-study group are saved for `2b` and `3_design_values`, with days after a monitor's method change flagged, along with site-month means for the five-year sites.

## Daily case study (2b)

Five-year sites (figure 2B.1): Ship Channel, Houston other and Dallas–Fort Worth hold 3, 1 and 3 for PM2.5; 6, 10 and 6 for ozone; and 4, 3 and 4 for NO₂. SO₂ has 3 Ship Channel sites and 1 in Houston other.

**Checks:** each comparison is rerun without the transition band, with the memo-list groups, with four-year sites added, without Deer Park #2 after its move, without days after method changes (Park Place and Harvard Street NO₂, Westhollow ozone), without the near-road PM2.5 site, without event days, and on days when at least half of each group's sites report. A check that leaves a comparison unchanged is dropped.

**What it finds:**
- **Ozone (figure 2B.2):** Dallas–Fort Worth has the most exceedance days per site in every year; the Ship Channel has the fewest in 3 of 5.
- **NO₂ (figure 2B.3):** the Ship Channel is highest in every year under every check, and NO₂ falls with distance from the channel (Spearman −0.72, p = 0.02, with four-year sites; p = 0.08 without the farthest site).

**Same-day differences (figures 2B.6 and 2B.7):** each group's daily value is the mean of its reporting sites, which cancels most shared weather. 95% ranges come from 1,000 resamples of 14-day blocks, because nearby days are linked.

| Same-day median (95% range) | Ship Channel minus Houston other | Runs holding | Houston minus Dallas–Fort Worth |
|---|---|---|---|
| NO₂ (ppb) | +1.15 (+0.81 to +1.41) | 7 of 7 | +1.77 (+1.26 to +2.26) |
| Ozone (ppb) | −0.97 (−1.11 to −0.77) | 6 of 7 (all but memo-list) | −4.00 (−4.87 to −3.27) |
| SO₂ (ppb) | +0.13 (+0.10 to +0.20) | 4 of 4 | None |
| PM2.5 (µg/m³) | −0.20 (−0.40 to −0.03) | 3 of 6 | +0.47 (+0.22 to +0.73) |

Houston minus Dallas–Fort Worth holds in all 19 runs. The PM2.5 gap does not hold up, and the SO₂ gap is far below the 2 ppb detection limit (figures 2B.4 and 2B.5).

## Hourly case study (2c)

**Hours (figure 2C.1):** ordinary hours are on a valid day, outside Uri, Beryl and wildfire flags (98.2% of hours). Results are rerun without Harvard Street (the one hourly site in the transition band), without its NO₂ hours after the method change and without Deer Park #2 after its move.

**Daily cycles (figures 2C.2 and 2C.3):** gaps are taken in the same hour, with each site counting equally in its group. Ship Channel NO₂ is higher and its ozone lower at **all 24 hours**, under every check, with both gaps widest late in the day (NO₂ +1.9 ppb at 17:00, ozone −3.0 ppb at 16:00). From April to October, 6 to 8 am weekend NO₂ is 36% below weekdays at the Ship Channel, against 42% in Houston other and 50% in Dallas–Fort Worth, consistent with more Ship Channel NO₂ from sources running all week.

**Ozone and NO₂ together (figure 2C.4):** NO + O₃ → NO₂ + O₂ swaps ozone for NO₂ one for one, so it leaves Ox (ozone + NO₂) unchanged. If the Ship Channel's lower ozone came only from this reaction, its Ox would match Houston other's.

| Ship Channel minus Houston other (ppb) | Ozone gap | Ox gap | Share of the ozone gap Ox closes |
|---|---|---|---|
| Main, all year | −1.90 | −0.91 (−1.24 to −0.58) | 52% |
| Without Harvard Street | −2.22 | −0.03 | 99% |
| Main, winter | −0.54 | +0.05 (−0.46 to +0.56) | All |

Ox closes at least half the gap under every check, consistent with fresh NO using up ozone near the channel. The data have no NO, so Ox cannot be regressed on NOx.

**SO₂ spike hours (figure 2C.5):** a spike is an hour at 5 ppb or more, 2.5 times the usual 2 ppb detection limit. Croquet spikes most often (5.4 per 1,000 hours); 96% of its spike hours fall between 9 am and 6 pm, consistent with a raised plume mixed down by daytime heating. Spikes last a median of one hour and seldom hit two sites at once, consistent with separate local plumes. On Deer Park #2 spike hours, NO₂ is 7.5 ppb above normal (+5.1 to +10.0).

**Validation:** a second seed changed none of the 51 headline ranges' verdicts. All six headline findings hold under every check that applies (`case_study_hourly_robustness.csv`), and all 15 checks in `case_study_hourly_validation.csv` pass.

## Ozone design values (3)

Appendix U takes each year's 4th-highest daily maximum 8-hour ozone, averages three years and truncates to three decimals. The value is valid with valid days on 90% of the ozone season on average and 75% in each year, and always valid above 0.070 ppm. Seasons come from EPA's monitor list (all year in Houston, March to November in Dallas–Fort Worth), and every day counts, events included.

| Houston Aldine | 2023 | 2024 | 2025 | 2023–2025 |
|---|---|---|---|---|
| 4th-highest day (ppm) | 0.078 | 0.097 | 0.073 | 0.082, as in EPA's file |
| Completeness | 87% | 90% | 94% | 90% on average |

- **All 22 case-study ozone sites:** above 0.070 ppm for 2023–2025, from 0.071 (Houston Monroe) to 0.085 (Deer Park #2).
- **Against EPA:** the values match at 61 of 66 site-windows. Each miss is 0.001 ppm low and none changes pass or fail: `1a` drops days with fewer than 13 of their 17 8-hour periods, which Appendix U keeps when they pass 0.070 ppm, and adding those 11 days back reproduces all 66 values.

**Validation:** all 8 checks in `design_value_validation.csv` pass.

## Saved files

- **`data/processed/`:** the `.rds` checkpoints, `data_dictionary.csv` (every saved column) and `checkpoint_manifest.csv` (size and MD5 of each checkpoint). CSV records sit in `phase1/`, `phase2/` and `phase3/`.
- **`figures/`:** every figure, named by script and number (`1b.01`, then `2b.01` to `2c.05`) and sized for a 6.5-inch page, with lettered panels, a key where the colours need one and a short source note. Text sits at least 4 pt inside every panel frame (`edge_text()` in `utils.R`). Spread across sites or days is drawn as box plots (`geom_box_whisker()` in `utils.R`): the box holds the middle half, the line is the median and the whiskers run from the 10th to the 90th percentile. 95% ranges are saved in the records.

## Known limits

- **SO₂ sits near zero:** 97% to 99% of hours at three of the four sites are below the detection limit, and Clinton's baseline drifts.
- **Small groups:** hourly ozone and NO₂ have two sites per group, and Houston other has one five-year PM2.5 site.
- **Distance as a proxy:** distance to the channel water stands in for distance to the plants along it.
- **No ozone on December 31** in the daily table, an EPA file artifact. The hourly table has these days.
- **Short high days:** cleaning drops ozone days with fewer than 13 of their 17 8-hour periods, so 5 of 66 case-study design values sit 0.001 ppm below EPA's.
- **Many comparisons:** dozens of ranges are reported without a multiple-comparison adjustment, so the results that hold under every check are the safest to cite.

## Sources

Regulation text was read on Cornell's Legal Information Institute. The official version is the eCFR ([Part 50](https://www.ecfr.gov/current/title-40/chapter-I/subchapter-C/part-50), [Part 58](https://www.ecfr.gov/current/title-40/chapter-I/subchapter-C/part-58)).

| Source | Used for |
|---|---|
| [EPA AirData download page](https://aqs.epa.gov/aqsweb/airdata/download_files.html) | The 25 daily and 15 hourly pollutant files, and `file_list.csv` with each file's row count |
| [EPA AirData file formats](https://aqs.epa.gov/aqsweb/airdata/FileFormats.html) | File columns, and local times as local standard time |
| [AQS methods code table](https://aqs.epa.gov/aqsweb/documents/codetables/methods_all.html) | FRM and FEM designations and method ranges |
| [AQS qualifier code table](https://aqs.epa.gov/aqsweb/documents/codetables/qualifiers.html) | The meaning of `RT` |
| [EPA NAAQS table](https://www.epa.gov/criteria-air-pollutants/naaqs-table) | Standard levels |
| [EPA Air Quality Design Values](https://www.epa.gov/air-trends/air-quality-design-values), ozone file for 2023–2025 (posted 8 June 2026) | The official design values the worked ones are checked against |
| [AirNow hourly data fact sheet](https://docs.airnowapi.org/docs/HourlyDataFactSheet.pdf) | Negative hourly readings as instrument drift |
| [40 CFR 50, Appendix N](https://www.law.cornell.edu/cfr/text/40/appendix-N_to_part_50), Table 1 and section 4.3 | PM2.5: 98th percentile ranks, quarterly means and rounding |
| [40 CFR 50, Appendix S](https://www.law.cornell.edu/cfr/text/40/appendix-S_to_part_50), sections 3.2(b) and 4.2(c), Table 1 | NO₂: complete days, 98th percentile ranks and rounding |
| [40 CFR 50, Appendix T](https://www.law.cornell.edu/cfr/text/40/appendix-T_to_part_50), sections 3.1(b) and 4.1(c), Table 1 | SO₂: complete days, 99th percentile ranks and rounding |
| [40 CFR 50, Appendix U](https://www.law.cornell.edu/cfr/text/40/appendix-U_to_part_50), sections 3(b) to 3(e), 4(a) and 4(b) | Ozone 8-hour means, valid days, truncation and design value completeness |
| [40 CFR 50.8](https://www.law.cornell.edu/cfr/text/40/50.8)(d) | CO rounding |
| [40 CFR 58, Appendix D](https://www.law.cornell.edu/cfr/text/40/appendix-D_to_part_58), Table D-3 | Ozone monitoring seasons by state |
| [USACE National Channel Framework](https://services7.arcgis.com/n1YM8pTrFmm7L4hs/ArcGIS/rest/services/National_Channel_Framework/FeatureServer), ChannelArea layer, downloaded 2026-10-22 | The 12 land-cut sections of the Houston Ship Channel that set the site groups |
| [TCEQ Region 12 2024 monitoring memo](https://www.tceq.texas.gov/downloads/toxicology/monitoring/air-evaluations/2024/reg12.pdf) | The memo-list grouping kept as a sensitivity check |
| [TCEQ 2024 state-initiative network changes](https://www.tceq.texas.gov/downloads/air-quality/air-monitoring/network/historical/2024-si-monitoring-network-changes.pdf) | The Park Place SO₂ deactivation recommendation |
| [Texas 2017 Annual Monitoring Network Plan (EPA archive)](https://19january2021snapshot.epa.gov/sites/static/files/2017-09/documents/txplan2017.pdf) | The four near-road NO₂ sites |
| [TCEQ DFW monitoring site list](https://www.tceq.texas.gov/airquality/airmod/data/dfw8h2/dfw8h2_site.html) | The Dallas–Fort Worth sites |
| [TCEQ biennial report on ozone nonattainment areas](https://www.tceq.texas.gov/publications/sfr/tceq-biennial-report/biennial-report-to-the-86th-legislature-fy2017-fy2018/agency-activities-air-quality-fy2017-2018) | The Dallas–Fort Worth nonattainment area |
| [Bayport Industrial District (Wikipedia)](https://en.wikipedia.org/wiki/Bayport_Industrial_District) | The industrial complex near Seabrook (a general reference) |

Event sources and their links are in the `source` column of `data/reference/events.csv`.
