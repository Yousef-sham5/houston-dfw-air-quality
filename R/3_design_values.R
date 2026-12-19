# SETUP ----
library(dplyr)
library(readr)
library(tidyr)
library(stringr)
library(lubridate)
library(janitor)
library(here)

source(here("R", "utils.R"))

stopifnot("readxl is installed (run R/0_setup.R)" = requireNamespace("readxl", quietly = TRUE))



# CONFIG ----
processed_dir <- here("data", "processed")

records_dir <- file.path(processed_dir, "phase3")

dir.create(records_dir, recursive = TRUE, showWarnings = FALSE)

input_files <- c("daily_case_study.rds", "daily_case_study_instruments.rds")

# EPA's ozone design value (40 CFR 50, Appendix U) for houston aldine, then every case-study ozone site,
# vs EPA's 2023-2025 design value file, downloaded from epa.gov/air-trends/air-quality-design-values on 2026-11-12
design_value_path <- here("data", "reference", "o3_designvalues_2023_2025_final_06_08_26.xlsx")

design_value_md5 <- "3845feca4954632cd990eb993ba03c28"

aldine_id <- "48-201-0024"

# appendix U 4(a) and 4(b): the standard, and the share of ozone-season days a valid design value needs, on avg over
# 3 years and in each year
ozone_standard_ppm <- 0.070

design_value_completeness <- c(average = 90, each_year = 75)

design_value_windows <- tibble(first_year = min(study_years):(max(study_years) - 2)) %>%
  mutate(last_year = first_year + 2)

stopifnot(
  "EPA's design value file is in data/reference" = file.exists(design_value_path),
  "The standard matches the 8-hour ozone level in utils.R" = ozone_standard_ppm == naaqs$level[naaqs$pollutant == "Ozone"],
  "Three windows: 2021-2023, 2022-2024 and 2023-2025" = nrow(design_value_windows) == 3 && max(design_value_windows$last_year) == 2025
)



# 1. OZONE DESIGN VALUE ----
# appendix U 3(e): design value = each year's 4th-highest daily max 8-hr ozone, averaged over 3 years and
# truncated to 3 decimals. 4(b): valid with valid days on 90% of the ozone season on avg and 75% each year,
# and anything over 0.070 ppm is always valid. worked for houston aldine, then every case-study ozone site, vs EPA
daily_case_study <- read_rds(file.path(processed_dir, "daily_case_study.rds"))

daily_case_study_instruments <- read_rds(file.path(processed_dir, "daily_case_study_instruments.rds"))

input_check <- read_csv(manifest_path, col_types = manifest_col_types) %>%
  filter(file %in% input_files) %>%
  mutate(md5_on_disk = unname(tools::md5sum(file.path(processed_dir, file))))

stopifnot(
  "The manifest lists both inputs" = setequal(input_check$file, input_files),
  "The inputs match the manifest (rerun 2a if not)" = all(input_check$md5 == input_check$md5_on_disk)
)

design_value_file_md5 <- unname(tools::md5sum(design_value_path))

stopifnot("EPA's design value file is the one saved on 2026-11-12" = tolower(design_value_file_md5) == design_value_md5)

read_design_value_sheet <- function(sheet, header_row) {
  readxl::read_excel(design_value_path, sheet = sheet, skip = header_row - 1, col_types = "text") %>%
    clean_names()
}

epa_site_status <- read_design_value_sheet("Table5. Site Status", 4)

epa_site_trends <- read_design_value_sheet("Table6. Site Trends", 4)

epa_monitors <- read_design_value_sheet("Appendix. Monitor Information", 2)

# five-year case-study ozone on every day incl. events, since EPA only drops the event days it agreed to exclude
design_value_days <- daily_case_study %>%
  filter(pollutant == "Ozone", is_five_year) %>%
  mutate(site_group = as.character(site_group)) %>%
  mutate(epa_site_id = str_remove_all(site_id, "-")) %>%
  select(site_group, site_id, epa_site_id, local_site_name, date_local, year, value, event_class)

design_value_seasons <- epa_monitors %>%
  filter(aqs_parameter_code == "44201", aqs_site_id %in% design_value_days$epa_site_id) %>%
  transmute(
    epa_site_id = aqs_site_id,
    season_begin = monitoring_season_begin_date,
    season_end = monitoring_season_end_date,
    naaqs_exclusion = coalesce(naaqs_exclusion_begin_date, ""),
    combination_site = coalesce(combination_site_id, "")
  )

design_value_site_seasons <- design_value_days %>%
  distinct(site_group, site_id, epa_site_id) %>%
  left_join(design_value_seasons, by = "epa_site_id", relationship = "one-to-one")

stopifnot(
  "Every case-study ozone site has one ozone monitor in EPA's file" =
    nrow(design_value_site_seasons) == 22 && !anyNA(design_value_site_seasons$season_begin),
  "Houston sites run all year and Dallas-Fort Worth sites from March to November" =
    all(with(design_value_site_seasons, if_else(
      site_group == "Dallas-Fort Worth",
      season_begin == "03-01" & season_end == "11-30",
      season_begin == "01-01" & season_end == "12-31"
    ))),
  "No case-study monitor has a NAAQS exclusion or a combined site in EPA's file" =
    all(design_value_site_seasons$naaqs_exclusion == "" & design_value_site_seasons$combination_site == "")
)

# one row per site and year: the season, valid days inside it, and the 4 highest days. a valid day here = a day
# 1a kept, which needs 13 of its 17 8-hr periods. appendix U 3(d) also keeps a shorter day over 0.070 ppm, which 1a
# drops, so a few high days EPA counts can be missing here
design_value_site_years <- design_value_days %>%
  inner_join(select(design_value_site_seasons, epa_site_id, season_begin, season_end), by = "epa_site_id", relationship = "many-to-one") %>%
  mutate(season_start = ymd(str_c(year, "-", season_begin))) %>%
  mutate(season_stop = ymd(str_c(year, "-", season_end))) %>%
  mutate(is_in_season = between(date_local, season_start, season_stop)) %>%
  arrange(site_id, year, desc(value), date_local) %>%
  summarise(
    season_days = as.integer(first(season_stop) - first(season_start)) + 1L,
    valid_days = sum(is_in_season),
    days_outside_season = sum(!is_in_season),
    event_days = sum(event_class != "None"),
    highest_ppm = value[1],
    highest_date = date_local[1],
    second_ppm = value[2],
    second_date = date_local[2],
    third_ppm = value[3],
    third_date = date_local[3],
    fourth_ppm = value[4],
    fourth_date = date_local[4],
    top_four_in_season = all(is_in_season[1:4]),
    .by = c(site_group, site_id, epa_site_id, local_site_name, year)
  ) %>%
  mutate(completeness_pct = 100 * valid_days / season_days)

stopifnot(
  "Five years for each of the 22 sites" = nrow(design_value_site_years) == 22 * length(study_years),
  "Every top-four day falls inside its ozone season, so the season leaves the 4th-highest day as it is" =
    all(design_value_site_years$top_four_in_season)
)

epa_site_years <- epa_site_status %>%
  filter(aqs_site_id %in% design_value_days$epa_site_id) %>%
  select(epa_site_id = aqs_site_id, matches("^x20\\d\\d_data_completeness"), matches("^x20\\d\\d_4th_highest")) %>%
  pivot_longer(-epa_site_id, names_to = c("year", ".value"), names_pattern = "^x(\\d{4})_(data_completeness|4th_highest).*$") %>%
  transmute(epa_site_id, year = as.numeric(year), epa_completeness_pct = as.numeric(data_completeness), epa_fourth_ppm = as.numeric(`4th_highest`))

design_value_site_years <- design_value_site_years %>%
  left_join(epa_site_years, by = c("epa_site_id", "year"), relationship = "one-to-one") %>%
  mutate(completeness_matches_epa = round_half_up(completeness_pct) == epa_completeness_pct) %>%
  mutate(fourth_matches_epa = abs(fourth_ppm - epa_fourth_ppm) < 1e-9)

design_values <- design_value_site_years %>%
  cross_join(design_value_windows) %>%
  filter(between(year, first_year, last_year)) %>%
  summarise(
    n_years = n(),
    mean_fourth_ppm = mean(fourth_ppm),
    mean_completeness_pct = mean(completeness_pct),
    lowest_completeness_pct = min(completeness_pct),
    .by = c(site_group, site_id, epa_site_id, local_site_name, first_year, last_year)
  ) %>%
  mutate(design_value_ppm = truncate_to(mean_fourth_ppm, 3)) %>%
  mutate(is_complete = mean_completeness_pct >= design_value_completeness[["average"]]) %>%
  mutate(is_complete = is_complete & lowest_completeness_pct >= design_value_completeness[["each_year"]]) %>%
  mutate(is_valid = is_complete | design_value_ppm > ozone_standard_ppm) %>%
  mutate(is_above_standard = design_value_ppm > ozone_standard_ppm)

epa_design_values <- epa_site_trends %>%
  filter(aqs_site_id %in% design_value_days$epa_site_id) %>%
  select(epa_site_id = aqs_site_id, matches("^x20\\d\\d_20\\d\\d_design_value")) %>%
  pivot_longer(-epa_site_id, names_to = "window", values_to = "epa_design_value_ppm") %>%
  transmute(
    epa_site_id,
    first_year = as.numeric(str_extract(window, "(?<=^x)\\d{4}")),
    epa_design_value_ppm = as.numeric(epa_design_value_ppm)
  ) %>%
  filter(first_year %in% design_value_windows$first_year)

epa_validity <- epa_site_status %>%
  filter(aqs_site_id %in% design_value_days$epa_site_id) %>%
  select(epa_site_id = aqs_site_id, epa_valid_value = matches("^valid_\\d{4}_\\d{4}_design_value")) %>%
  transmute(epa_site_id, first_year = max(design_value_windows$first_year), epa_is_valid = !is.na(as.numeric(epa_valid_value)))

design_values <- design_values %>%
  left_join(epa_design_values, by = c("epa_site_id", "first_year"), relationship = "one-to-one") %>%
  left_join(epa_validity, by = c("epa_site_id", "first_year"), relationship = "one-to-one") %>%
  mutate(gap_to_epa_ppm = design_value_ppm - epa_design_value_ppm) %>%
  mutate(matches_epa = abs(gap_to_epa_ppm) < 1e-9)

aldine_years <- design_value_site_years %>%
  filter(site_id == aldine_id, year >= max(design_value_windows$first_year))

aldine_value <- design_values %>%
  filter(site_id == aldine_id, first_year == max(design_value_windows$first_year))

cat("\nHouston Aldine, 2023 to 2025, worked through Appendix U\n")
aldine_years %>%
  select(year, season_days, valid_days, completeness_pct, epa_completeness_pct, highest_ppm, fourth_ppm, fourth_date, epa_fourth_ppm) %>%
  as.data.frame() %>%
  print()
cat(sprintf(
  "(%.3f + %.3f + %.3f) / 3 = %.5f ppm, truncated to %.3f ppm; EPA %.3f ppm. Completeness %.1f%% on average, lowest %.1f%%.\n",
  aldine_years$fourth_ppm[1], aldine_years$fourth_ppm[2], aldine_years$fourth_ppm[3], aldine_value$mean_fourth_ppm, aldine_value$design_value_ppm,
  aldine_value$epa_design_value_ppm, aldine_value$mean_completeness_pct, aldine_value$lowest_completeness_pct
))

design_value_matches <- design_values %>%
  summarise(
    n_sites = n(),
    n_matching_epa = sum(matches_epa),
    n_above_standard = sum(is_above_standard),
    n_valid = sum(is_valid),
    lowest_ppm = min(design_value_ppm),
    highest_ppm = max(design_value_ppm),
    .by = c(first_year, last_year)
  )

design_value_groups <- design_values %>%
  summarise(
    n_sites = n(),
    n_above_standard = sum(is_above_standard),
    median_ppm = median(design_value_ppm),
    highest_ppm = max(design_value_ppm),
    .by = c(first_year, last_year, site_group)
  )

design_value_misses <- design_values %>%
  filter(!matches_epa)

print(as.data.frame(design_value_matches))

print(as.data.frame(design_value_groups))

print(as.data.frame(select(design_value_misses, local_site_name, first_year, last_year, design_value_ppm, epa_design_value_ppm, gap_to_epa_ppm)))

# misses vs EPA fit the days 1a drops: it needs 13 of a day's 17 8-hr periods, while appendix U 3(d) also
# keeps a shorter day over 0.070 ppm. so EPA can count a few more high days
checked_site_years <- design_value_site_years %>%
  filter(!is.na(epa_fourth_ppm))

completeness_gaps <- checked_site_years$epa_completeness_pct - round_half_up(checked_site_years$completeness_pct)

latest_window <- max(design_value_windows$first_year)

latest_values <- design_values %>%
  filter(first_year == latest_window)

stopifnot(
  "Aldine's completeness and 4th-highest day match EPA in 2023, 2024 and 2025" =
    nrow(aldine_years) == 3 && all(aldine_years$completeness_matches_epa) && all(aldine_years$fourth_matches_epa),
  "Aldine's 2023-2025 design value is 0.082 ppm, valid and above the standard, as in EPA's file" =
    isTRUE(all.equal(aldine_value$design_value_ppm, 0.082)) && aldine_value$matches_epa && aldine_value$is_valid && aldine_value$is_above_standard,
  "Design values match EPA at 20, 20 and 21 of 22 sites for 2021-2023, 2022-2024 and 2023-2025" =
    identical(design_value_matches$n_matching_epa, c(20L, 20L, 21L)),
  "Every miss is 0.001 ppm below EPA, as missing high days would make it" =
    nrow(design_value_misses) == 5 && all(abs(design_value_misses$gap_to_epa_ppm + 0.001) < 1e-9),
  "No miss changes whether a site is above the standard" =
    all((design_value_misses$design_value_ppm > ozone_standard_ppm) == (design_value_misses$epa_design_value_ppm > ozone_standard_ppm)),
  "The 4th-highest day matches EPA at 64 of 66 site-years, and EPA's is higher at the other two" =
    sum(checked_site_years$fourth_matches_epa) == 64 && all(checked_site_years$epa_fourth_ppm >= checked_site_years$fourth_ppm - 1e-9),
  "Completeness matches EPA or sits 1 point below it at every site-year" =
    length(completeness_gaps) == 66 && all(completeness_gaps %in% c(0, 1)),
  "Validity matches EPA for 2023-2025 at every site" = all(latest_values$is_valid == latest_values$epa_is_valid),
  "All 22 case-study ozone sites are above the standard for 2023-2025" = all(latest_values$is_above_standard) && nrow(latest_values) == 22
)

cat(
  "Completeness equal to EPA at", sum(completeness_gaps == 0), "of", length(completeness_gaps), "site-years and 1 point below at",
  sum(completeness_gaps == 1), "\n"
)

# appendix U 3(d) also counts a day with under 13 of its 17 8-hr periods once it's over 0.070 ppm, and 1a drops
# those. adding them back from the raw files, for the monitors 1a kept, should close all 5 misses
raw_ozone_paths <- here("data", "raw", "daily", str_c("daily_44201_", study_years, ".csv"))

stopifnot("The raw daily ozone files are in data/raw/daily (see the README)" = all(file.exists(raw_ozone_paths)))

raw_ozone_cols <- cols_only(
  `State Code`         = col_character(),
  `County Code`        = col_character(),
  `Site Num`           = col_character(),
  `POC`                = col_integer(),
  `Pollutant Standard` = col_character(),
  `Date Local`         = col_date(),
  `Event Type`         = col_character(),
  `Observation Count`  = col_integer(),
  `1st Max Value`      = col_double(),
  `Method Code`        = col_character()
)

kept_ozone_monitors <- daily_case_study_instruments %>%
  filter(pollutant == "Ozone") %>%
  distinct(site_id, poc, method_code)

short_high_days <- read_csv(raw_ozone_paths, col_types = raw_ozone_cols) %>%
  clean_names() %>%
  rename(first_max_value = x1st_max_value) %>%
  mutate(site_id = str_c(state_code, county_code, site_num, sep = "-")) %>%
  filter(site_id %in% design_value_days$site_id) %>%
  filter(pollutant_standard == "Ozone 8-hour 2015", event_type != "Excluded") %>%
  filter(observation_count < 13, first_max_value > ozone_standard_ppm) %>%
  semi_join(kept_ozone_monitors, by = c("site_id", "poc", "method_code")) %>%
  anti_join(design_value_days, by = c("site_id", "date_local")) %>%
  summarise(value = max(first_max_value), .by = c(site_id, date_local)) %>%
  mutate(year = year(date_local)) %>%
  inner_join(select(design_value_site_seasons, site_id, season_begin, season_end), by = "site_id", relationship = "many-to-one") %>%
  filter(between(date_local, ymd(str_c(year, "-", season_begin)), ymd(str_c(year, "-", season_end)))) %>%
  select(site_id, date_local, year, value)

design_values_with_short_days <- design_value_days %>%
  select(site_id, date_local, year, value) %>%
  bind_rows(short_high_days) %>%
  arrange(site_id, year, desc(value)) %>%
  summarise(fourth_ppm = value[4], .by = c(site_id, year)) %>%
  cross_join(design_value_windows) %>%
  filter(between(year, first_year, last_year)) %>%
  summarise(mean_fourth_ppm = mean(fourth_ppm), .by = c(site_id, first_year)) %>%
  mutate(design_value_ppm = truncate_to(mean_fourth_ppm, 3)) %>%
  inner_join(select(design_values, site_id, first_year, epa_design_value_ppm), by = c("site_id", "first_year"), relationship = "one-to-one") %>%
  mutate(matches_epa = abs(design_value_ppm - epa_design_value_ppm) < 1e-9)

cat("Short high days added back:", nrow(short_high_days), "\n")

stopifnot(
  "Adding back the 11 short high days 1a drops matches EPA at all 66 site-windows" =
    nrow(short_high_days) == 11 && nrow(design_values_with_short_days) == 66 && all(design_values_with_short_days$matches_epa)
)

design_value_year_record <- design_value_site_years %>%
  mutate(site_group = factor(site_group, levels = names(site_group_colours))) %>%
  select(
    site_group, site_id, local_site_name, year, season_days, valid_days, completeness_pct, epa_completeness_pct, completeness_matches_epa,
    days_outside_season, event_days, highest_ppm, highest_date, second_ppm, second_date, third_ppm, third_date, fourth_ppm, fourth_date,
    epa_fourth_ppm, fourth_matches_epa
  ) %>%
  arrange(site_group, site_id, year) %>%
  mutate(completeness_pct = round(completeness_pct, 2))

design_value_record <- design_values %>%
  mutate(site_group = factor(site_group, levels = names(site_group_colours))) %>%
  select(
    site_group, site_id, local_site_name, first_year, last_year, mean_fourth_ppm, design_value_ppm, mean_completeness_pct, lowest_completeness_pct,
    is_complete, is_valid, is_above_standard, epa_design_value_ppm, epa_is_valid, gap_to_epa_ppm, matches_epa
  ) %>%
  arrange(site_group, site_id, first_year) %>%
  mutate(mean_fourth_ppm = round(mean_fourth_ppm, 5)) %>%
  mutate(across(c(mean_completeness_pct, lowest_completeness_pct), \(x) round(x, 2))) %>%
  mutate(gap_to_epa_ppm = round(gap_to_epa_ppm, 3))

stopifnot(
  "One year row per site and year" = !anyDuplicated(select(design_value_year_record, site_id, year)) && nrow(design_value_year_record) == 110,
  "One window row per site and window" = !anyDuplicated(select(design_value_record, site_id, first_year)) && nrow(design_value_record) == 66,
  "EPA's numbers fill the years and windows its file covers" =
    sum(!is.na(design_value_year_record$epa_fourth_ppm)) == 66 && !anyNA(design_value_record$epa_design_value_ppm)
)

design_value_records <- list(
  design_value_years = design_value_year_record,
  design_values = design_value_record
)

save_records(design_value_records, records_dir)

design_value_dictionary <- tribble(
  ~table,               ~column,                    ~description,
  "design_value_years", "site_group",               "Case-study group",
  "design_value_years", "site_id",                  "AQS site ID of a five-year case-study ozone site",
  "design_value_years", "local_site_name",          "Site name given by the reporting agency",
  "design_value_years", "year",                     "Calendar year",
  "design_value_years", "season_days",              "Ozone-season days in EPA's file: all year in Houston, Mar to Nov in DFW",
  "design_value_years", "valid_days",               "Days in the season with a daily maximum 8-hour value after 1a's cleaning",
  "design_value_years", "completeness_pct",         "valid_days / season_days x 100 (Appendix U 4(b))",
  "design_value_years", "epa_completeness_pct",     "EPA's completeness for the year, whole percent; NA before 2023",
  "design_value_years", "completeness_matches_epa", "TRUE when completeness_pct rounded half up equals EPA's; NA before 2023",
  "design_value_years", "days_outside_season",      "Days with data outside the season; in the top four days, out of completeness",
  "design_value_years", "event_days",               "Days in an events.csv window, kept as EPA keeps them",
  "design_value_years", "highest_ppm",              "Highest daily maximum 8-hour ozone of the year, ppm",
  "design_value_years", "highest_date",             "Date of highest_ppm; the earliest on a tie",
  "design_value_years", "second_ppm",               "Second-highest daily maximum 8-hour ozone, ppm",
  "design_value_years", "second_date",              "Date of second_ppm",
  "design_value_years", "third_ppm",                "Third-highest daily maximum 8-hour ozone, ppm",
  "design_value_years", "third_date",               "Date of third_ppm",
  "design_value_years", "fourth_ppm",               "Fourth-highest daily maximum 8-hour ozone (Appendix U 3(e)), ppm",
  "design_value_years", "fourth_date",              "Date of fourth_ppm",
  "design_value_years", "epa_fourth_ppm",           "EPA's fourth-highest value for the year, ppm; NA before 2023",
  "design_value_years", "fourth_matches_epa",       "TRUE when fourth_ppm equals EPA's; NA before 2023",
  "design_values",      "site_group",               "Case-study group",
  "design_values",      "site_id",                  "AQS site ID of a five-year case-study ozone site",
  "design_values",      "local_site_name",          "Site name given by the reporting agency",
  "design_values",      "first_year",               "First year of the three-year window",
  "design_values",      "last_year",                "Last year of the three-year window",
  "design_values",      "mean_fourth_ppm",          "Mean of the three yearly fourth-highest values, before truncation, ppm",
  "design_values",      "design_value_ppm",         "mean_fourth_ppm truncated to three decimals (Appendix U 3(e)), ppm",
  "design_values",      "mean_completeness_pct",    "Mean of the three yearly completeness_pct values",
  "design_values",      "lowest_completeness_pct",  "Lowest yearly completeness_pct in the window",
  "design_values",      "is_complete",              "TRUE with a mean of 90% or more and every year at 75% or more (Appendix U 4(b))",
  "design_values",      "is_valid",                 "TRUE when is_complete or the design value is above 0.070 ppm (Appendix U 4(b))",
  "design_values",      "is_above_standard",        "TRUE above 0.070 ppm: the site misses the standard (Appendix U 4(a))",
  "design_values",      "epa_design_value_ppm",     "EPA's design value for the window from its 2023-2025 file, ppm",
  "design_values",      "epa_is_valid",             "TRUE when EPA lists the value as valid; NA before 2023-2025",
  "design_values",      "gap_to_epa_ppm",           "design_value_ppm - epa_design_value_ppm",
  "design_values",      "matches_epa",              "TRUE when design_value_ppm equals EPA's"
)

design_value_dictionary <- document_tables(design_value_records, design_value_dictionary)

replace_own_rows(design_value_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))

rm(epa_site_status, epa_site_trends, epa_monitors, design_value_days)
invisible(gc())



# 2. VALIDATE AND SAVE ----
# last step: an observed / expected / passed table of the input, the design values and the saved files
latest_design_values <- design_value_record %>%
  filter(first_year == latest_window)

aldine_design_value <- latest_design_values %>%
  filter(site_id == aldine_id)

case_ozone_counts <- latest_design_values %>%
  count(site_group)

ours_above_standard <- design_value_record$design_value_ppm > ozone_standard_ppm

epa_above_standard <- design_value_record$epa_design_value_ppm > ozone_standard_ppm

verdict_changes <- sum(ours_above_standard != epa_above_standard)

short_day_matches <- sum(design_values_with_short_days$matches_epa)

inputs_matching <- sum(input_check$md5 == input_check$md5_on_disk)

record_paths <- file.path(records_dir, str_c(names(design_value_records), ".csv"))

documented_tables <- read_csv(data_dictionary_path, col_types = cols(.default = col_character())) %>%
  distinct(table) %>%
  pull(table)

undocumented_tables <- sum(!names(design_value_records) %in% documented_tables)

tables_over_limit <- sum(file.size(record_paths) / 2^20 >= github_limit_mib)

stopifnot("Aldine has one 2023-2025 design value" = nrow(aldine_design_value) == 1)

count_checks <- tribble(
  ~check,                                                                   ~observed,                            ~expected,
  "Inputs whose MD5 matches the manifest",                                  inputs_matching,                      length(input_files),
  "Site-windows whose design value matches EPA's",                          sum(design_value_record$matches_epa), 61,
  "Design value misses that change whether a site is above the standard",   verdict_changes,                      0,
  "Site-windows matching EPA once the short high days are added back",      short_day_matches,                    66,
  "Saved Phase 3 tables without data dictionary rows (this section aside)", undocumented_tables,                  0,
  "Saved Phase 3 tables at or over the GitHub limit",                       tables_over_limit,                    0
) %>%
  mutate(observed = as.character(observed)) %>%
  mutate(expected = as.character(expected))

aldine_values_text <- str_c(sprintf("%.3f", aldine_design_value$design_value_ppm), "/", sprintf("%.3f", aldine_design_value$epa_design_value_ppm))

text_checks <- tribble(
  ~check,                                                        ~observed,                                        ~expected,
  "Case-study ozone sites: Ship Channel, Houston other, DFW",    str_flatten(case_ozone_counts$n, collapse = "/"), "6/10/6",
  "Houston Aldine 2023-2025 design value: ours and EPA's, ppm",  aldine_values_text,                               "0.082/0.082"
)

design_value_validation <- bind_rows(count_checks, text_checks) %>%
  mutate(passed = observed == expected)

print(design_value_validation, n = Inf, width = Inf)

stopifnot("Every Phase 3 validation check passed" = all(design_value_validation$passed))

# validation table gets saved last so it covers every other file
validation_records <- list(
  design_value_validation = design_value_validation
)

save_records(validation_records, records_dir)

validation_dictionary <- tribble(
  ~table,                    ~column,    ~description,
  "design_value_validation", "check",    "What section 2 checks: the input, the design values or the saved files",
  "design_value_validation", "observed", "Value found in this run",
  "design_value_validation", "expected", "Value the check requires",
  "design_value_validation", "passed",   "TRUE when observed equals expected; the script stops otherwise"
)

validation_dictionary <- document_tables(validation_records, validation_dictionary)

replace_own_rows(validation_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))
