# SETUP ----
library(dplyr)
library(readr)
library(stringr)
library(lubridate)
library(janitor)
library(here)

source(here("R", "utils.R"))



# CONFIG ----
processed_dir <- here("data", "processed")

records_dir <- file.path(processed_dir, "phase2")

case_study_pollutants <- c("PM2.5", "Ozone", "NO2", "SO2")

harris_groups_path <- here("data", "reference", "harris_site_channel_distance.csv")

parameter_codes <- tribble(
  ~pollutant, ~parameter_code,
  "PM2.5",    88101L,
  "Ozone",    44201L,
  "NO2",      42602L,
  "SO2",      42401L,
  "CO",       42101L
) %>%
  mutate(pollutant = factor(pollutant, levels = pollutant_levels))

# first daily value on the new method at monitors that changed method during the study.
# harvard street's first hourly value on 186 is 2024-04-22, first complete day 2024-04-23.
# clinton kept its FRM filter and added a T640X next to it so its averaged site-days mix both from then on
method_changes <- tribble(
  ~site_id,      ~pollutant, ~new_method_code, ~change_date,
  "48-201-0417", "NO2",      "186",            "2024-04-23",
  "48-201-0416", "NO2",      "186",            "2023-11-09",
  "48-201-1039", "PM2.5",    "738",            "2023-03-17",
  "48-201-0066", "Ozone",    "087",            "2024-04-02",
  "48-201-1035", "PM2.5",    "638",            "2024-10-16"
) %>%
  mutate(pollutant = factor(pollutant, levels = pollutant_levels)) %>%
  mutate(change_date = ymd(change_date))

fireworks_events <- c("July 4 fireworks", "New Year fireworks")

partial_winter_years <- c(min(study_years), max(study_years) + 1)

stopifnot(
  "1b has written the Harris site groups (run 1b first)" = file.exists(harris_groups_path),
  "Case-study pollutants are daily pollutants other than CO" = setequal(case_study_pollutants, setdiff(pollutant_levels, "CO")),
  "One parameter code per pollutant" = setequal(parameter_codes$pollutant, pollutant_levels),
  "Partial winters are 2021 and 2026" = identical(partial_winter_years, c(2021, 2026))
)



# 1. ONE ROW PER SITE AND DAY ----
aqs_long_clean <- read_rds(file.path(processed_dir, "aqs_long_clean.rds"))

sites <- read_rds(file.path(processed_dir, "sites.rds"))

site_coverage <- read_rds(file.path(processed_dir, "site_coverage.rds"))

input_files <- c("aqs_long_clean.rds", "sites.rds", "site_coverage.rds")

input_check <- read_csv(manifest_path, col_types = manifest_col_types) %>%
  filter(file %in% input_files) %>%
  mutate(md5_on_disk = unname(tools::md5sum(file.path(processed_dir, file))))

stopifnot(
  "The manifest lists the three daily checkpoints" = setequal(input_check$file, input_files),
  "The daily checkpoints match the manifest (rerun 1a if not)" = all(input_check$md5 == input_check$md5_on_disk),
  "aqs_long_clean has the manifest's row count" =
    nrow(aqs_long_clean) == input_check$rows[input_check$file == "aqs_long_clean.rds"],
  "Pollutant levels match the daily table" = identical(levels(aqs_long_clean$pollutant), pollutant_levels)
)

method_types <- read_methods_ref() %>%
  distinct(parameter_code, method_code, method_type)

stopifnot(
  "One FRM/FEM type per parameter and method code" =
    !anyDuplicated(select(method_types, parameter_code, method_code))
)

daily_instruments <- aqs_long_clean %>%
  left_join(parameter_codes, by = "pollutant", relationship = "many-to-one") %>%
  left_join(method_types, by = c("parameter_code", "method_code"), relationship = "many-to-one")

rm(aqs_long_clean)
invisible(gc())

daily_instruments <- daily_instruments %>%
  mutate(value = if_else(pollutant == "PM2.5", arithmetic_mean, first_max_value))

# sorting puts each site-day's instruments next to each other so they can be numbered + counted in one
# pass. group_by() on 5M site-days takes minutes
daily_instruments <- daily_instruments %>%
  arrange(pollutant, site_id, date_local)

daily_instruments <- daily_instruments %>%
  mutate(is_new_site_day = pollutant != lag(pollutant) | site_id != lag(site_id) | date_local != lag(date_local)) %>%
  mutate(is_new_site_day = coalesce(is_new_site_day, TRUE)) %>%
  mutate(site_day_id = cumsum(is_new_site_day)) %>%
  mutate(n_instruments = tabulate(site_day_id)[site_day_id])

site_day_key <- str_c(daily_instruments$pollutant, daily_instruments$site_id, daily_instruments$date_local)

site_day_index <- match(site_day_key, unique(site_day_key))

stopifnot(
  "Instrument counts match an independent count on every row" =
    identical(tabulate(site_day_index)[site_day_index], daily_instruments$n_instruments)
)

rm(site_day_key, site_day_index)

stopifnot(
  "Every instrument-day has an FRM or FEM method type" = all(daily_instruments$method_type %in% c("FRM", "FEM")),
  "Every instrument-day has a value" = !anyNA(daily_instruments$value)
)

method_change_check <- method_changes %>%
  left_join(
    daily_instruments %>%
      semi_join(method_changes, by = c("site_id", "pollutant")) %>%
      group_by(site_id, pollutant, method_code) %>%
      summarise(first_date = min(date_local), .groups = "drop"),
    by = c("site_id", "pollutant", "new_method_code" = "method_code"),
    relationship = "one-to-one"
  )

print(method_change_check)

stopifnot(
  "Each listed method change starts on its listed date" =
    all(method_change_check$first_date == method_change_check$change_date)
)

# a site-day's rows sit together, so a label that differs from the row above in the same site-day = conflict
collocated_label_conflicts <- daily_instruments %>%
  mutate(label = coalesce(event_name, "")) %>%
  mutate(previous_label = lag(label)) %>%
  filter(!is_new_site_day, label != previous_label)

stopifnot("Collocated instruments never carry two different event labels" = nrow(collocated_label_conflicts) == 0)

site_day_columns <- c(
  "pollutant", "site_id", "state_code", "county_code", "date_local", "year", "month", "year_month",
  "day_of_year", "season", "season_year", "day_of_week", "is_weekend", "units_of_measure", "event_name",
  "n_instruments"
)

single_instrument_days <- daily_instruments %>%
  filter(n_instruments == 1) %>%
  mutate(method_types = method_type) %>%
  mutate(is_agency_event_flagged = event_type == "Included") %>%
  select(site_day_id, all_of(site_day_columns), method_types, value, is_agency_event_flagged)

# collocated instruments averaged per site-day. a day with both kinds reads "FEM+FRM".
# rowsum() totals everything in one pass, a grouped summarise() takes like a minute
collocated_rows <- daily_instruments %>%
  filter(n_instruments > 1)

collocated_totals <- rowsum(
  cbind(
    value_total = collocated_rows$value,
    n_fem = collocated_rows$method_type == "FEM",
    n_frm = collocated_rows$method_type == "FRM",
    n_included = collocated_rows$event_type == "Included"
  ),
  group = collocated_rows$site_day_id
)

collocated_values <- as_tibble(collocated_totals) %>%
  mutate(site_day_id = as.integer(rownames(collocated_totals))) %>%
  mutate(value = value_total / (n_fem + n_frm)) %>%
  mutate(method_types = case_when(n_fem > 0 & n_frm > 0 ~ "FEM+FRM", n_fem > 0 ~ "FEM", .default = "FRM")) %>%
  mutate(is_agency_event_flagged = n_included > 0) %>%
  select(site_day_id, method_types, value, is_agency_event_flagged)

collocated_days <- collocated_rows %>%
  distinct(site_day_id, .keep_all = TRUE) %>%
  select(site_day_id, all_of(site_day_columns)) %>%
  inner_join(collocated_values, by = "site_day_id", relationship = "one-to-one")

daily_sites <- bind_rows(single_instrument_days, collocated_days) %>%
  arrange(site_day_id) %>%
  select(-site_day_id)

rm(single_instrument_days, collocated_rows, collocated_totals, collocated_values, collocated_days)
invisible(gc())

daily_sites <- daily_sites %>%
  left_join(site_coverage, by = c("pollutant", "site_id"), relationship = "many-to-one") %>%
  mutate(is_five_year = n_years_active == length(study_years))

daily_sites <- daily_sites %>%
  left_join(
    select(sites, site_id, local_site_name, state_name, cbsa_name),
    by = "site_id",
    relationship = "many-to-one"
  )

daily_sites <- daily_sites %>%
  mutate(
    event_class = case_when(
      is.na(event_name) ~ "None",
      event_name %in% fireworks_events ~ "Fireworks",
      .default = "Event"
    )
  ) %>%
  mutate(event_class = factor(event_class, levels = c("None", "Event", "Fireworks")))

daily_sites <- daily_sites %>%
  mutate(is_full_season = !(season == "Winter" & season_year %in% partial_winter_years))

site_days_expected <- max(daily_instruments$site_day_id)

unlisted_event_names <- daily_sites %>%
  filter(!is.na(event_name)) %>%
  distinct(event_name) %>%
  filter(!event_name %in% read_events()$event_name)

partial_winter_months <- daily_sites %>%
  filter(!is_full_season) %>%
  distinct(year, month)

stopifnot(
  "One row per pollutant, site and day" = nrow(daily_sites) == site_days_expected,
  "Every instrument-day is counted once" = sum(daily_sites$n_instruments) == nrow(daily_instruments),
  "Every site-day has a value" = !anyNA(daily_sites$value),
  "Every site-pollutant has a coverage count" = !anyNA(daily_sites$n_years_active),
  "Every site-day has site metadata" = !anyNA(daily_sites$state_name),
  "Only fireworks labels come from outside events.csv" = setequal(unlisted_event_names$event_name, fireworks_events),
  "Partial winters are Jan-Feb 2021 and Dec 2025 only" =
    setequal(paste(partial_winter_months$year, partial_winter_months$month), c("2021 Jan", "2021 Feb", "2025 Dec"))
)

collocation_summary <- daily_sites %>%
  group_by(pollutant) %>%
  summarise(
    site_days = n(),
    collocated_site_days = sum(n_instruments > 1),
    pct_collocated = round(100 * mean(n_instruments > 1), 1),
    pct_case_study_collocated = round(100 * mean(n_instruments[str_sub(site_id, 1, 6) %in% region_lookup$county_id] > 1), 1),
    five_year_sites = n_distinct(site_id[is_five_year]),
    .groups = "drop"
  )

print(collocation_summary)

daily_sites %>%
  filter(pollutant == "PM2.5") %>%
  count(method_types) %>%
  print()



# 2. HOW THE NETWORK CHANGED ----
# rows = instrument-days, the rows of 1a's cleaned table. sites = sites reporting the pollutant that year
first_year <- min(study_years)

last_year <- max(study_years)

rows_per_year <- daily_instruments %>%
  count(pollutant, year, name = "n_rows")

sites_per_year <- daily_sites %>%
  distinct(pollutant, year, site_id) %>%
  count(pollutant, year, name = "n_sites")

stopifnot(
  "Every pollutant reports in every study year" =
    nrow(rows_per_year) == length(pollutant_levels) * length(study_years) && nrow(sites_per_year) == nrow(rows_per_year),
  "Yearly rows add up to every instrument-day" = sum(rows_per_year$n_rows) == nrow(daily_instruments)
)

five_year_sites <- daily_sites %>%
  summarise(
    n_sites_ever = n_distinct(site_id),
    n_five_year_sites = n_distinct(site_id[is_five_year]),
    .by = pollutant
  )

national_network_change <- rows_per_year %>%
  inner_join(sites_per_year, by = c("pollutant", "year"), relationship = "one-to-one") %>%
  summarise(
    rows_first_year = n_rows[year == first_year],
    rows_last_year = n_rows[year == last_year],
    sites_first_year = n_sites[year == first_year],
    sites_last_year = n_sites[year == last_year],
    .by = pollutant
  ) %>%
  mutate(pct_change_rows = round(100 * (rows_last_year / rows_first_year - 1), 1)) %>%
  mutate(pct_change_sites = round(100 * (sites_last_year / sites_first_year - 1), 1)) %>%
  inner_join(five_year_sites, by = "pollutant", relationship = "one-to-one") %>%
  mutate(pct_five_year = round(100 * n_five_year_sites / n_sites_ever, 1)) %>%
  arrange(pollutant)

print(national_network_change, width = Inf)

network_change_of <- function(gas, column) {
  national_network_change[[column]][national_network_change$pollutant == gas]
}

# the README and methodology quote these
stopifnot(
  "PM2.5 rows grew 23.6%, SO2 and CO rows fell 17.9% and 17.8%" =
    identical(vapply(c("PM2.5", "SO2", "CO"), network_change_of, numeric(1), column = "pct_change_rows"), c(PM2.5 = 23.6, SO2 = -17.9, CO = -17.8)),
  "Five-year sites: ozone 964, PM2.5 769, NO2 312, SO2 301, CO 135" =
    identical(vapply(c("Ozone", "PM2.5", "NO2", "SO2", "CO"), network_change_of, integer(1), column = "n_five_year_sites"), c(Ozone = 964L, PM2.5 = 769L, NO2 = 312L, SO2 = 301L, CO = 135L))
)

network_records <- list(national_network_change = national_network_change)

save_records(network_records, records_dir)

network_dictionary <- tribble(
  ~table,                    ~column,             ~description,
  "national_network_change", "pollutant",         "PM2.5, Ozone, NO2, SO2 or CO",
  "national_network_change", "rows_first_year",   "Cleaned rows (instrument-days) in 2021, all sites nationwide",
  "national_network_change", "rows_last_year",    "Cleaned rows (instrument-days) in 2025, all sites nationwide",
  "national_network_change", "sites_first_year",  "Sites reporting the pollutant in 2021",
  "national_network_change", "sites_last_year",   "Sites reporting the pollutant in 2025",
  "national_network_change", "pct_change_rows",   "Change in rows from 2021 to 2025, %",
  "national_network_change", "pct_change_sites",  "Change in reporting sites from 2021 to 2025, %",
  "national_network_change", "n_sites_ever",      "Sites reporting the pollutant in any study year",
  "national_network_change", "n_five_year_sites", "Sites meeting the 75% completeness rule in all five study years",
  "national_network_change", "pct_five_year",     "Five-year sites as a share of n_sites_ever, %"
)

network_dictionary <- document_tables(network_records, network_dictionary)

replace_own_rows(network_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))



# 3. SAVE THE CASE-STUDY CHECKPOINT ----
# site-days for every harris, dallas, tarrant site in a case-study group, flagging days on a monitor's new
# method. 2b starts from these files so the national table only gets built here. harris sites get the group 1b
# set from distance to the channel, the bayport-adjacent site is in neither houston group
harris_groups <- read_csv(
  harris_groups_path,
  col_types = cols_only(site_id = col_character(), km_to_channel = col_double(), site_group = col_character())
)

site_groups <- daily_sites %>%
  distinct(site_id) %>%
  mutate(county_id = str_sub(site_id, 1, 6)) %>%
  inner_join(region_lookup, by = "county_id", relationship = "many-to-one") %>%
  left_join(select(harris_groups, site_id, houston_group = site_group), by = "site_id", relationship = "one-to-one") %>%
  mutate(site_group = if_else(region == "Houston", houston_group, "Dallas-Fort Worth"))

harris_sites_without_group <- site_groups %>%
  filter(region == "Houston", is.na(site_group))

site_groups <- site_groups %>%
  filter(site_group %in% names(site_group_colours)) %>%
  mutate(site_group = factor(site_group, levels = names(site_group_colours))) %>%
  select(site_id, region, site_group)

stopifnot(
  "Every Harris site in the daily data has a group from 1b (rerun 1b if not)" = nrow(harris_sites_without_group) == 0,
  "9 Harris sites with daily data are within the Ship Channel cutoff" = sum(site_groups$site_group == "Houston Ship Channel") == 9,
  "Group labels match the chart colours" = all(levels(site_groups$site_group) == names(site_group_colours))
)

daily_case_study <- daily_sites %>%
  filter(pollutant %in% case_study_pollutants) %>%
  inner_join(site_groups, by = "site_id", relationship = "many-to-one")

daily_case_study <- daily_case_study %>%
  left_join(select(method_changes, site_id, pollutant, change_date), by = c("site_id", "pollutant"), relationship = "many-to-one") %>%
  mutate(is_post_method_change = coalesce(date_local >= change_date, FALSE)) %>%
  select(-change_date)

daily_case_study <- daily_case_study %>%
  select(
    site_id, local_site_name, site_group, region, pollutant, date_local, year, month, year_month, season, season_year,
    is_full_season, day_of_week, is_weekend, units_of_measure, value, n_instruments, method_types, n_years_active,
    is_five_year, event_name, event_class, is_agency_event_flagged, is_post_method_change
  ) %>%
  arrange(pollutant, site_id, date_local)

daily_case_study_instruments <- daily_instruments %>%
  semi_join(daily_case_study, by = c("pollutant", "site_id")) %>%
  select(site_id, pollutant, poc, method_code, method_type, date_local, value) %>%
  arrange(pollutant, site_id, poc, date_local)

# PM2.5 sampling interval per site-year from 1a's thresholds on the median gap between sampled days
# (up to 1.5 days = daily, up to 4.5 = 1-in-3). gases sample every day
pm25_intervals <- daily_case_study %>%
  filter(pollutant == "PM2.5") %>%
  summarise(median_gap_days = median(as.numeric(diff(date_local))), .by = c(pollutant, site_id, year)) %>%
  mutate(sampling_interval = case_when(median_gap_days > 4.5 ~ 6, median_gap_days > 1.5 ~ 3, .default = 1)) %>%
  select(pollutant, site_id, year, sampling_interval)

ozone_winter_years <- daily_case_study %>%
  filter(pollutant == "Ozone", is_five_year) %>%
  summarise(has_winter_data = any(month %in% c("Dec", "Jan")), .by = c(site_id, year)) %>%
  summarise(n_winter_years = sum(has_winter_data), .by = site_id)

stopifnot(
  "Every five-year case-study ozone site reports in December or January every year" =
    nrow(ozone_winter_years) == 22 && all(ozone_winter_years$n_winter_years == length(study_years))
)

# one row per five-year site-month with the mean of all days and ordinary days. a site-month's complete with 75%+
# of the days its schedule expects. daily_case_study is sorted by pollutant, site, date so each site-month's days
# sit together and rowsum() totals them in one pass
month_site_days <- daily_case_study %>%
  filter(is_five_year) %>%
  mutate(is_new_site_month = pollutant != lag(pollutant) | site_id != lag(site_id) | year_month != lag(year_month)) %>%
  mutate(is_new_site_month = coalesce(is_new_site_month, TRUE)) %>%
  mutate(site_month_id = cumsum(is_new_site_month))

site_month_totals <- rowsum(
  cbind(
    n_days = rep(1, nrow(month_site_days)),
    value_total = month_site_days$value,
    n_ordinary_days = month_site_days$event_class == "None",
    ordinary_total = month_site_days$value * (month_site_days$event_class == "None")
  ),
  group = month_site_days$site_month_id
)

daily_case_study_months <- month_site_days %>%
  filter(is_new_site_month) %>%
  select(site_month_id, site_id, site_group, region, pollutant, year, month, year_month, season, season_year, is_full_season) %>%
  inner_join(
    as_tibble(site_month_totals) %>%
      mutate(site_month_id = as.integer(rownames(site_month_totals))),
    by = "site_month_id",
    relationship = "one-to-one"
  ) %>%
  mutate(mean_value = value_total / n_days) %>%
  mutate(mean_ordinary = if_else(n_ordinary_days > 0, ordinary_total / n_ordinary_days, NA_real_)) %>%
  left_join(pm25_intervals, by = c("pollutant", "site_id", "year"), relationship = "many-to-one") %>%
  mutate(sampling_interval = coalesce(sampling_interval, 1)) %>%
  mutate(expected_days = as.numeric(days_in_month(year_month)) / sampling_interval) %>%
  mutate(is_complete = n_days >= 0.75 * expected_days)

daily_case_study_months <- daily_case_study_months %>%
  select(
    site_id, site_group, region, pollutant, year, month, year_month, season, season_year, is_full_season,
    n_days, n_ordinary_days, sampling_interval, expected_days, is_complete, mean_value, mean_ordinary
  ) %>%
  arrange(pollutant, site_id, year_month)

rm(month_site_days, site_month_totals)

case_study_keys <- daily_case_study %>%
  count(pollutant, site_id, date_local) %>%
  filter(n > 1)

five_year_case_study_sites <- daily_case_study %>%
  filter(is_five_year) %>%
  distinct(pollutant, site_group, site_id) %>%
  count(pollutant, site_group, name = "n_sites")

print(five_year_case_study_sites)

first_flagged_days <- daily_case_study %>%
  filter(is_post_method_change) %>%
  summarise(first_flagged = min(date_local), .by = c(site_id, pollutant)) %>%
  right_join(method_changes, by = c("site_id", "pollutant"), relationship = "one-to-one")

five_year_case_study_days <- daily_case_study %>%
  filter(is_five_year) %>%
  nrow()

stopifnot(
  "One row per pollutant, site and day" = nrow(case_study_keys) == 0,
  "Every case-study site-day has a group and a value" = !anyNA(daily_case_study$site_group) && !anyNA(daily_case_study$value),
  "No Bayport-adjacent site is saved" =
    !any(daily_case_study$site_id %in% harris_groups$site_id[harris_groups$site_group == "Excluded: Bayport-adjacent"]),
  "Only Harris, Dallas and Tarrant sites are saved" = all(str_sub(daily_case_study$site_id, 1, 6) %in% region_lookup$county_id),
  "Five-year sites per group: PM2.5 3, 1, 3; ozone 6, 10, 6; NO2 4, 3, 4; SO2 3, 1, 0" =
    identical(five_year_case_study_sites$n_sites, c(3L, 1L, 3L, 6L, 10L, 6L, 4L, 3L, 4L, 3L, 1L)),
  "Every listed method change is flagged from its first day" = all(first_flagged_days$first_flagged == first_flagged_days$change_date),
  "Instrument-days add up to the site-days' instrument counts" =
    nrow(daily_case_study_instruments) == sum(daily_case_study$n_instruments),
  "Site-months hold every five-year case-study site-day once" = sum(daily_case_study_months$n_days) == five_year_case_study_days
)

case_study_checkpoint <- list(
  daily_case_study = daily_case_study,
  daily_case_study_instruments = daily_case_study_instruments,
  daily_case_study_months = daily_case_study_months
)

case_study_checkpoint_paths <- save_checkpoints(case_study_checkpoint, processed_dir)

case_study_dictionary <- tribble(
  ~table,                         ~column,                   ~description,
  "daily_case_study",             "site_id",                 "AQS site ID: state-county-site; joins to sites, aqs_long_clean and hourly_case_study",
  "daily_case_study",             "local_site_name",         "Site name given by the reporting agency",
  "daily_case_study",             "site_group",              "Case-study group: Houston Ship Channel, Houston other or Dallas-Fort Worth",
  "daily_case_study",             "region",                  "Houston or Dallas-Fort Worth",
  "daily_case_study",             "pollutant",               "PM2.5, Ozone, NO2 or SO2; CO is left out of the case study",
  "daily_case_study",             "date_local",              "Sample date in local time",
  "daily_case_study",             "year",                    "Calendar year",
  "daily_case_study",             "month",                   "Month, ordered Jan to Dec",
  "daily_case_study",             "year_month",              "First day of the month",
  "daily_case_study",             "season",                  "Meteorological season; winter is Dec to Feb",
  "daily_case_study",             "season_year",             "Year the season belongs to; December counts toward the next year's winter",
  "daily_case_study",             "is_full_season",          "FALSE in the partial winters inside the window (Jan to Feb 2021 and Dec 2025)",
  "daily_case_study",             "day_of_week",             "Day of the week, ordered Mon to Sun",
  "daily_case_study",             "is_weekend",              "TRUE on Saturday and Sunday",
  "daily_case_study",             "units_of_measure",        "Units of the original values (ppm, ppb, or µg/m³ at local conditions)",
  "daily_case_study",             "value",                   "PM2.5 daily mean or gas daily max in original units; collocated instruments averaged",
  "daily_case_study",             "n_instruments",           "Instruments averaged into the site-day",
  "daily_case_study",             "method_types",            "FRM, FEM or FEM+FRM for the instruments averaged that day",
  "daily_case_study",             "n_years_active",          "Study years (0 to 5) in which the site met the 75% completeness rule for the pollutant",
  "daily_case_study",             "is_five_year",            "TRUE when the site has all five study years for the pollutant",
  "daily_case_study",             "event_name",              "Event from events.csv or a fireworks window; NA when no event applies",
  "daily_case_study",             "event_class",             "None, Event (an events.csv window) or Fireworks (PM2.5 only)",
  "daily_case_study",             "is_agency_event_flagged", "TRUE when any instrument that day has EPA's exceptional-event flag (Included)",
  "daily_case_study",             "is_post_method_change",   "TRUE on or after the site's method change in 2a CONFIG method_changes (5 monitors)",
  "daily_case_study_instruments", "site_id",                 "AQS site ID; joins to daily_case_study",
  "daily_case_study_instruments", "pollutant",               "PM2.5, Ozone, NO2 or SO2",
  "daily_case_study_instruments", "poc",                     "Parameter occurrence code; separates instruments of one pollutant at one site",
  "daily_case_study_instruments", "method_code",             "AQS method code; FRM or FEM methods only",
  "daily_case_study_instruments", "method_type",             "FRM or FEM, from EPA's methods table",
  "daily_case_study_instruments", "date_local",              "Sample date in local time",
  "daily_case_study_instruments", "value",                   "The instrument's PM2.5 daily mean or gas daily maximum in original units",
  "daily_case_study_months",      "site_id",                 "AQS site ID; five-year sites only",
  "daily_case_study_months",      "site_group",              "Case-study group: Houston Ship Channel, Houston other or Dallas-Fort Worth",
  "daily_case_study_months",      "region",                  "Houston or Dallas-Fort Worth",
  "daily_case_study_months",      "pollutant",               "PM2.5, Ozone, NO2 or SO2",
  "daily_case_study_months",      "year",                    "Calendar year",
  "daily_case_study_months",      "month",                   "Month, ordered Jan to Dec",
  "daily_case_study_months",      "year_month",              "First day of the month",
  "daily_case_study_months",      "season",                  "Meteorological season; winter is Dec to Feb",
  "daily_case_study_months",      "season_year",             "Year the season belongs to; December counts toward the next year's winter",
  "daily_case_study_months",      "is_full_season",          "FALSE in the partial winters inside the window (Jan to Feb 2021 and Dec 2025)",
  "daily_case_study_months",      "n_days",                  "Days with data in the site-month",
  "daily_case_study_months",      "n_ordinary_days",         "Days with data and no event or fireworks label",
  "daily_case_study_months",      "sampling_interval",       "Days between scheduled samples: 1, 3 or 6 for PM2.5, 1 for the gases",
  "daily_case_study_months",      "expected_days",           "Days in the month divided by the sampling interval",
  "daily_case_study_months",      "is_complete",             "TRUE with at least 75% of the expected days; only these enter monthly profiles",
  "daily_case_study_months",      "mean_value",              "Mean of the site-month's daily values in original units",
  "daily_case_study_months",      "mean_ordinary",           "Mean over days with no event or fireworks label; NA when the month has none"
)

case_study_dictionary <- document_tables(case_study_checkpoint, case_study_dictionary)

# 1a and 1c add their own rows to these shared files, only these 3 tables' rows get replaced here
replace_own_rows(case_study_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))

case_study_manifest <- manifest_rows(case_study_checkpoint, case_study_checkpoint_paths)

stopifnot("Every case-study file is under GitHub's 100 MiB limit" = all(case_study_manifest$under_github_limit))

checkpoint_manifest <- replace_own_rows(case_study_manifest, manifest_path, key = "file", col_types = manifest_col_types)

print(checkpoint_manifest, width = Inf)
