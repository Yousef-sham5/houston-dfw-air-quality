# Air Pollutant Differential Analysis of Houston's Refinery Corridor

This project uses R to clean and explore five years of EPA Air Quality System (AQS) data for PM2.5, ozone, NO₂, SO₂ and CO. The national daily data hold 8.9 million records, 5.56 million after cleaning. The case study adds hourly pollutant data for 16 monitors in Houston and Dallas–Fort Worth (661,545 monitor-hours).

**Status:** Complete. Phases 1 to 3 hold the analysis. Five years is too short to separate a trend from year-to-year weather, so the project does not test trends. 13 figures.

## Research question

How do pollutant levels and NAAQS compliance near the Houston Ship Channel, lined with refineries and chemical plants in east Harris County, compare with the rest of Harris County and with Dallas–Fort Worth (Dallas and Tarrant counties)? Ship Channel sites are Harris County monitors within 7.5 km of the channel. Comparing within Houston keeps the weather about the same, and Dallas–Fort Worth helps separate an industrial signal from general city pollution.

## Methods at a glance

| Phase | Techniques | Status |
|---|---|---|
| 1. Import and cleaning | Daily data for 5 pollutants nationwide, and hourly pollutants for 16 monitors at 9 sites. Row counts checked against EPA's; unusual readings flagged and kept | Done |
| 2. Exploratory analysis | Same-day group differences, daily cycles, an Ox (ozone + NO₂) test and SO₂ spikes, with block-bootstrap ranges and every result rerun under every check | Done |
| 3. Design values | Appendix U ozone design values for the 22 case-study ozone sites, checked against EPA's official file | Done |

## Data quality highlights

- Cleaning cut 8,930,992 raw rows to 5,557,574; most of the 37.8% removed were repeat summaries of the same monitor and day.
- Methods are checked against EPA's FRM/FEM table, and 313,057 raw T640/T640X PM2.5 rows were replaced by EPA's corrected versions.
- 22 sourced events are labelled, and named assertions, a data dictionary and checkpoint MD5s guard each step.
- The hourly data rebuild all 27,747 daily maximums exactly. A site move and a method change are checked against neighbours and flagged.

## Findings (Phase 2)

Groups are compared on the same day or hour, with 95% block-bootstrap ranges, and rerun under every check that changes them. Each hourly group has two ozone and NO₂ sites.

- **NO₂:** the Ship Channel is 1.15 ppb above Houston other (0.81 to 1.41) in every year, at all 24 hours and under every check, consistent with nearby NOx sources.
- **Ozone:** the Ship Channel is 0.97 ppb below Houston other, and Houston is 4.0 ppb below Dallas–Fort Worth. SO₂ and PM2.5 show no useful gap.
- **Why ozone is lower (Ox):** adding NO₂ back to ozone closes 52% of the Ship Channel's ozone gap, or 99% without Harvard Street (the hourly Houston other site nearest the channel), consistent with fresh NO using up ozone.
- **SO₂ spikes (an hour at 5 ppb or more):** spikes last about an hour and rarely hit two sites at once, consistent with local plumes. Croquet's come by day.
- **Checks:** all six main hourly findings hold under every check that applies and with a second random seed (`case_study_hourly_robustness.csv`).

## Findings (Phase 3)

Design values use every day at the 22 case-study ozone sites.

- **Ozone design values:** Houston Aldine's 2023–2025 value is (0.078 + 0.097 + 0.073) / 3, truncated to 0.082 ppm, matching EPA's file. All 22 case-study ozone sites are above the 0.070 ppm standard, and the method matches EPA at 61 of 66 site-windows (each miss 0.001 ppm low). Adding back the 11 short high-ozone days that cleaning drops matches all 66.
- **Checks:** all 8 validation checks pass.

## Conclusions

Hypotheses:

- **More NO₂ near the channel: supported.** Higher in every year, on the same days and at all 24 hours, under every check.
- **Less ozone because fresh NO uses it up: supported in part.** Ox closes 52% of the ozone gap, or 99% without Harvard Street.
- **SO₂ from short local plumes: supported.** One-hour spikes over a background below the detection limit.

Ozone standard:

- **Every case-study ozone site misses the standard:** all 22, the lower-ozone Ship Channel sites included, are above 0.070 ppm for 2023–2025.

## Engineering angle

Gas readings are converted to µg/m³ with the ideal gas law (RT/P = 24.465 L/mol at 25 °C and 1 atm). The Ox test is built on the NO + O₃ → NO₂ + O₂ balance.

## Tech stack

R: `dplyr`, `tidyr`, `readr`, `readxl`, `stringr`, `lubridate`, `janitor`, `purrr` and `jsonlite` for data; `ggplot2`, `patchwork`, `scales`, `ragg` and `systemfonts` for figures; `here`, `lobstr` and `renv` for project setup. Git and GitHub.

## Reproduce

Data come from the [EPA AirData download page](https://aqs.epa.gov/aqsweb/airdata/download_files.html) (public domain; file versions dated 2026-06-25).

1. **Daily Data:** the 2021–2025 zips for 88101 (PM2.5), 44201 (ozone), 42602 (NO₂), 42401 (SO₂) and 42101 (CO), unzipped into `data/raw/daily/`.
2. **Hourly Data:** the 2021–2025 Criteria Gases zips for 44201, 42602 and 42401 into `data/raw/hourly/`. Leave them zipped.
3. Open `EPA AQS Project.Rproj`, run `R/0_setup.R` once and restart R. `renv::restore()` gives the exact package versions (R 4.6.1).
4. Source the scripts in order: `1a`, `1b`, `1c`, `2a`, `2b`, `2c`, `3`. The first run of `1c` is slow; later runs reuse the case-study rows it saves in `data/hourly_filtered/`.

The figures use Arial, so RStudio's Plots pane needs its Graphics Backend set to AGG. Spread across sites or days is drawn as box plots: box = middle half, line = median, whiskers = 10th to 90th percentile.

## Repository structure

<details>
<summary>Show folder layout</summary>

```text
EPA AQS Project/
├── data/
│   ├── raw/                # not tracked
│   ├── hourly_filtered/    # not tracked: cached case-study rows
│   ├── reference/          # method table, events, channel shape, site groups, EPA ozone design values
│   └── processed/          # checkpoints (.rds), data dictionary and manifest
│       ├── phase1/         # CSV records
│       ├── phase2/         # CSV records
│       └── phase3/         # CSV records
├── R/                      # scripts, run in order, and utils.R
├── figures/                # numbered, one folder per phase
│   ├── phase1/             # 1b.01_ site map
│   └── phase2/             # 2b.01_ to 2b.07_, 2c.01_ to 2c.05_
├── docs/                   # methodology.md
├── renv.lock               # package versions used
└── README.md
```

</details>

## Limitations

- **Changing network:** from 2021 to 2025, PM2.5 rows grew 23.6% and SO₂ and CO rows fell about 18%, so levels use five-year sites only (`national_network_change.csv`).
- **Screening values:** every year is checked against today's standards, including the 9.0 µg/m³ annual PM2.5 level set in 2024. Three-year design values are worked out only for the 22 case-study ozone sites.
- **Weather and placement:** seasonal and weekend comparisons do not control for weather, and monitors are not placed at random.
- **Site groups:** distance to the channel stands in for distance to the plants along it.
- **Small hourly groups:** two ozone and NO₂ sites per group, so the hourly results describe those sites.
- **No NO or NOx data:** Ox shows how much of the ozone gap titration explains, but the rest cannot be split into local and regional parts.
- **Many comparisons:** dozens of ranges are reported with no multiple-comparison correction, so the results that hold under every check are the safest to cite.

## Author

Yousef Shamsaldeen | [LinkedIn](https://www.linkedin.com/in/yshamsaldeen/)
