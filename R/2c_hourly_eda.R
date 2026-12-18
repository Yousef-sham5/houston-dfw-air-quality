# SETUP ----
library(dplyr)
library(readr)
library(tidyr)
library(stringr)
library(lubridate)
library(ggplot2)
library(scales)
library(patchwork)
library(here)

source(here("R", "utils.R"))



# FIGURE STYLE ----
# journal-style figures (helpers in utils.R). these settings override utils.R's colours + fonts here only
stopifnot("Arial is installed, since 2c figures use it" = str_detect(systemfonts::match_fonts("Arial")$path, regex("arial", ignore_case = TRUE)))

chart_fonts[] <- "Arial"

chart_ink[c("primary", "secondary", "muted", "grid", "axis")] <- c("#000000", "#333333", "#666666", "#EBEBEB", "#999999")

chart_fills[c("accent", "other", "band")] <- c("#1D5D9B", "#B5B5B5", "#F2F2F2")

site_group_colours[] <- c("#D55E00", "#0072B2", "#009E73")

chart_sizes[c("key", "label")] <- c(7, 6.5)

figures_dir <- here("figures", "phase2")



# CONFIG ----
processed_dir <- here("data", "processed")

records_dir <- file.path(processed_dir, "phase2")

dir.create(records_dir, recursive = TRUE, showWarnings = FALSE)

# hourly pollutants from 1c
hourly_file <- "hourly_case_study.rds"

hourly_pollutants <- c("Ozone", "NO2", "SO2")

harris_groups_path <- here("data", "reference", "harris_site_channel_distance.csv")

# distance rule from 1b. houston other sites in the transition band are closer to the channel than the rest so
# one check drops them
ship_channel_km <- 7.5

transition_km <- 15

transition_band <- str_c(ship_channel_km, " to ", transition_km, " km")

study_start <- make_date(min(study_years), 1, 1)

study_end <- make_date(max(study_years), 12, 31)

possible_hours <- 24 * (as.numeric(study_end - study_start) + 1)

covered_month_share <- 0.75

# the 2 texas events in the hourly data. 2b covers them so 2c keeps their hours out of the ordinary ones
case_study_events <- c("Winter Storm Uri", "Hurricane Beryl")

# weekday holidays apr-oct that weekend comparisons drop, NO2 on them looks more like a sunday: memorial day
# (last mon of may), july 4th as observed (fri if jul 4 is a sat, mon if it's a sun) and labor day (first mon of sep)
weekday_holidays <- tibble(year = study_years) %>%
  mutate(july_4 = make_date(year, 7, 4)) %>%
  mutate(`Memorial Day` = floor_date(make_date(year, 5, 31), "week", week_start = 1)) %>%
  mutate(`Independence Day` = july_4 + case_when(wday(july_4, week_start = 1) == 6 ~ -1, wday(july_4, week_start = 1) == 7 ~ 1, .default = 0)) %>%
  mutate(`Labor Day` = floor_date(make_date(year, 9, 7), "week", week_start = 1)) %>%
  select(-july_4) %>%
  pivot_longer(-year, names_to = "holiday", values_to = "date_local")

hourly_check_levels <- c(
  "Main",
  "Without the transition band",
  "Without hours after the method change",
  "Without Deer Park #2 after its move"
)

# daily cycles (section 2). hours are local standard time all year, so a 7-9 am summer rush hour on DST
# shows up as hours 6-8. the afternoon window brackets the ozone peak
cycle_pollutants <- c("Ozone", "NO2")

morning_hours <- 6:8

afternoon_hours <- 12:16

weekend_months <- 4:10

# 95% ranges for the gaps like 2b section 6: days resampled 1,000 times in 14-day runs bc nearby
# days share weather and aren't independent. the seed keeps the ranges the same every run
bootstrap_block_days <- 14

bootstrap_reps <- 1000

bootstrap_seed <- 2026

# SO2 spike hours (section 4): 5+ ppb, same cutoff as 2b and 2.5x the 2 ppb MDL at 3 of
# the 4 sites. 10 ppb is a check. daytime = 9 am to 6 pm, when daytime heating mixes the air near the ground
so2_spike_ppb <- 5

so2_check_spike_ppb <- 10

daytime_hours <- 9:17

# section 5 redraws the headline 95% ranges with a 2nd seed, if an end moves more than this share of the range's
# width validation fails, like 2b
bootstrap_check_seed <- 2027

bootstrap_seed_tolerance <- 0.1

stopifnot(
  "The five study years hold 43,824 hours" = possible_hours == 43824,
  "The SO2 check cutoff is above the main one" = so2_check_spike_ppb > so2_spike_ppb,
  "The cycle pollutants are hourly pollutants" = all(cycle_pollutants %in% hourly_pollutants),
  "The morning and afternoon windows do not overlap" = !any(morning_hours %in% afternoon_hours),
  "1b has written the Harris site groups (run 1b first)" = file.exists(harris_groups_path),
  "The transition band starts at the Ship Channel cutoff" = ship_channel_km < transition_km,
  "Both events are in events.csv" = all(case_study_events %in% read_events()$event_name),
  "Three holidays in each study year, all on weekdays" =
    nrow(weekday_holidays) == 3 * length(study_years) && all(wday(weekday_holidays$date_local, week_start = 1) <= 5),
  "Holiday dates match the federal calendar" =
    all(ymd(c("2021-05-31", "2021-07-05", "2023-07-04", "2025-05-26", "2025-09-01")) %in% weekday_holidays$date_local),
  "The seed check uses a different seed" = bootstrap_check_seed != bootstrap_seed
)



# 1. HOURLY SITES, COVERAGE AND FLAGS ----
hourly_case_study <- read_rds(file.path(processed_dir, "hourly_case_study.rds"))

input_check <- read_csv(manifest_path, col_types = manifest_col_types) %>%
  filter(file == hourly_file) %>%
  mutate(md5_on_disk = unname(tools::md5sum(file.path(processed_dir, file))))

harris_groups <- read_csv(
  harris_groups_path,
  col_types = cols(
    site_id = col_character(),
    local_site_name = col_character(),
    latitude = col_double(),
    longitude = col_double(),
    km_to_channel = col_double(),
    distance_band = col_character(),
    site_group = col_character(),
    in_memo_list = col_logical(),
    memo_site_group = col_character()
  )
)

monitors <- hourly_case_study %>%
  distinct(site_group, region, site_id, local_site_name, pollutant)

# houston sites must have the group 1b set from distance, a mismatch means 1c ran before the latest 1b
houston_group_check <- monitors %>%
  filter(region == "Houston") %>%
  distinct(site_id, site_group) %>%
  inner_join(
    select(harris_groups, site_id, group_from_1b = site_group, memo_site_group),
    by = "site_id", relationship = "one-to-one"
  )

houston_site_count <- n_distinct(monitors$site_id[monitors$region == "Houston"])

event_names <- unique(na.omit(hourly_case_study$event_name))

stopifnot(
  "The manifest lists the hourly file once" = nrow(input_check) == 1,
  "The input matches the manifest (rerun 1c if not)" = input_check$md5 == input_check$md5_on_disk,
  "Row count matches the manifest" = input_check$rows == nrow(hourly_case_study),
  "16 monitors at 9 sites" = nrow(monitors) == 16 && n_distinct(monitors$site_id) == 9,
  "Only ozone, NO2 and SO2" = setequal(monitors$pollutant, hourly_pollutants),
  "Every group has a chart colour" = all(monitors$site_group %in% names(site_group_colours)),
  "One row per monitor and hour" = !anyDuplicated(hourly_case_study[c("site_id", "pollutant", "datetime_utc")]),
  "Every Houston hourly site has a distance from 1b" = nrow(houston_group_check) == houston_site_count,
  "Houston groups match 1b (rerun 1c after 1b if not)" = all(houston_group_check$site_group == houston_group_check$group_from_1b),
  "The memo-list grouping moves no hourly site" = all(houston_group_check$site_group == houston_group_check$memo_site_group),
  "The hourly events are Uri and Beryl" = setequal(event_names, case_study_events)
)

hourly <- hourly_case_study %>%
  mutate(site_group = factor(site_group, levels = names(site_group_colours))) %>%
  mutate(pollutant = factor(pollutant, levels = hourly_pollutants))

# hour rules every later section uses. a valid day follows the daily rule (ozone: 13 of 17 8-hr means, NO2 and SO2: 18
# of 24 hours). ordinary hours also skip uri, beryl and wildfire-flagged hours
hourly <- hourly %>%
  mutate(is_valid_day = if_else(pollutant == "Ozone", coalesce(is_valid_ozone_day, FALSE), is_complete_day)) %>%
  mutate(is_ordinary_hour = is_valid_day & is.na(event_name) & !is_wildfire_flagged) %>%
  mutate(is_weekday_holiday = date_local %in% weekday_holidays$date_local)

site_roles <- monitors %>%
  distinct(site_id, site_group) %>%
  left_join(select(harris_groups, site_id, km_to_channel, distance_band), by = "site_id", relationship = "one-to-one") %>%
  mutate(in_transition_band = coalesce(distance_band == transition_band & site_group == "Houston other", FALSE))

hourly <- hourly %>%
  left_join(select(site_roles, site_id, in_transition_band), by = "site_id", relationship = "many-to-one")

transition_sites <- site_roles$site_id[site_roles$in_transition_band]

dfw_sites <- site_roles %>%
  filter(site_group == "Dallas-Fort Worth")

stopifnot(
  "Houston Harvard Street is the one hourly site in the transition band" = identical(transition_sites, "48-201-0417"),
  "Dallas-Fort Worth sites have no channel distance" = all(is.na(dfw_sites$km_to_channel))
)

method_change_starts <- hourly %>%
  filter(is_post_method_change) %>%
  summarise(method_change_from = min(date_local), .by = c(site_id, pollutant))

relocation_starts <- hourly %>%
  filter(is_post_relocation) %>%
  summarise(relocated_from = min(date_local), .by = c(site_id, pollutant))

print(method_change_starts)
print(relocation_starts)

stopifnot(
  "Only Harvard Street NO2 changed method, from 2024-04-22" =
    nrow(method_change_starts) == 1 && method_change_starts$site_id == "48-201-0417" &&
    method_change_starts$pollutant == "NO2" && method_change_starts$method_change_from == ymd("2024-04-22"),
  "Deer Park #2 is flagged from 2025-05-30 for all three pollutants" =
    nrow(relocation_starts) == 3 && all(relocation_starts$site_id == "48-201-1039") &&
    all(relocation_starts$relocated_from == ymd("2025-05-30"))
)

year_hours <- tibble(year = study_years) %>%
  mutate(hours_in_year = 24 * (365 + leap_year(year)))

hours_per_year <- hourly %>%
  mutate(year = year(date_local)) %>%
  count(site_id, pollutant, year) %>%
  inner_join(year_hours, by = "year", relationship = "many-to-one") %>%
  mutate(pct_hours = round(100 * n / hours_in_year, 1)) %>%
  mutate(year = str_c("pct_hours_", year)) %>%
  select(site_id, pollutant, year, pct_hours) %>%
  pivot_wider(names_from = year, values_from = pct_hours, values_fill = 0)

hourly_inventory <- hourly %>%
  summarise(
    method_codes = str_c(sort(unique(method_code)), collapse = "; "),
    first_hour = format(min(datetime_local), "%Y-%m-%d %H:%M"),
    last_hour = format(max(datetime_local), "%Y-%m-%d %H:%M"),
    n_hours = n(),
    n_valid_day_hours = sum(is_valid_day),
    n_event_hours = sum(!is.na(event_name)),
    n_wildfire_hours = sum(is_wildfire_flagged),
    n_ordinary_hours = sum(is_ordinary_hour),
    n_holiday_hours = sum(is_weekday_holiday),
    n_post_method_change_hours = sum(is_post_method_change),
    n_post_relocation_hours = sum(is_post_relocation),
    pct_below_mdl = round(100 * mean(below_mdl), 1),
    .by = c(site_group, region, site_id, local_site_name, pollutant)
  )

hourly_inventory <- hourly_inventory %>%
  mutate(pct_hours = round(100 * n_hours / possible_hours, 1)) %>%
  mutate(pct_ordinary_hours = round(100 * n_ordinary_hours / possible_hours, 1)) %>%
  left_join(hours_per_year, by = c("site_id", "pollutant"), relationship = "one-to-one") %>%
  left_join(select(site_roles, site_id, km_to_channel, distance_band, in_transition_band), by = "site_id", relationship = "many-to-one") %>%
  left_join(method_change_starts, by = c("site_id", "pollutant"), relationship = "one-to-one") %>%
  left_join(relocation_starts, by = c("site_id", "pollutant"), relationship = "one-to-one")

hourly_inventory <- hourly_inventory %>%
  mutate(
    left_out_in_checks = case_when(
      in_transition_band & n_post_method_change_hours > 0 ~ "Without the transition band; without hours after the method change",
      in_transition_band ~ "Without the transition band",
      n_post_relocation_hours > 0 ~ "Without Deer Park #2 after its move",
      .default = NA_character_
    )
  )

hourly_inventory <- hourly_inventory %>%
  select(
    site_group, region, site_id, local_site_name, pollutant, km_to_channel, distance_band, in_transition_band,
    left_out_in_checks, method_codes, method_change_from, relocated_from, first_hour, last_hour, n_hours, pct_hours,
    starts_with("pct_hours_"), n_valid_day_hours, n_event_hours, n_wildfire_hours, n_ordinary_hours, pct_ordinary_hours,
    n_holiday_hours, n_post_method_change_hours, n_post_relocation_hours, pct_below_mdl
  ) %>%
  arrange(pollutant, site_group, local_site_name)

hourly_inventory %>%
  select(pollutant, site_group, local_site_name, pct_hours, pct_ordinary_hours, pct_below_mdl) %>%
  print(n = Inf, width = Inf)

stopifnot(
  "One row per monitor" = nrow(hourly_inventory) == 16 && !anyDuplicated(hourly_inventory[c("site_id", "pollutant")]),
  "The inventory holds every hour" = sum(hourly_inventory$n_hours) == nrow(hourly),
  "142 wildfire-flagged ozone hours" = sum(hourly_inventory$n_wildfire_hours) == 142,
  "14,108 Harvard Street NO2 hours after the method change" = sum(hourly_inventory$n_post_method_change_hours) == 14108,
  "Ordinary hours are a subset of all hours" = all(hourly_inventory$n_ordinary_hours <= hourly_inventory$n_valid_day_hours)
)

# same hours under each check, stacked with a site_set label. reused in sections 2 to 4, only pass the columns a
# step needs bc 4 copies of the full table won't fit in memory nicely
hourly_site_sets <- function(hours) {
  versions <- list(
    hours %>%
      mutate(site_set = "Main"),
    hours %>%
      filter(!in_transition_band) %>%
      mutate(site_set = "Without the transition band"),
    hours %>%
      filter(!is_post_method_change) %>%
      mutate(site_set = "Without hours after the method change"),
    hours %>%
      filter(!is_post_relocation) %>%
      mutate(site_set = "Without Deer Park #2 after its move")
  )
  bind_rows(versions) %>%
    mutate(site_set = factor(site_set, levels = hourly_check_levels))
}

ordinary_site_sets <- hourly %>%
  filter(is_ordinary_hour) %>%
  select(pollutant, site_group, site_id, datetime_utc, in_transition_band, is_post_method_change, is_post_relocation) %>%
  hourly_site_sets()

site_set_counts <- ordinary_site_sets %>%
  summarise(n_monitors = n_distinct(site_id), n_hours = n(), .by = c(site_set, pollutant, site_group)) %>%
  arrange(site_set, pollutant, site_group)

print(site_set_counts, n = Inf)

main_monitor_counts <- site_set_counts$n_monitors[site_set_counts$site_set == "Main"]

transition_monitor_counts <- site_set_counts$n_monitors[site_set_counts$site_set == "Without the transition band"]

stopifnot(
  "Main monitors per group: ozone 2, 2, 2; NO2 2, 2, 2; SO2 3, 1" = identical(main_monitor_counts, c(2L, 2L, 2L, 2L, 2L, 2L, 3L, 1L)),
  "Without the transition band, Houston other has Bayland Park alone for ozone and NO2" =
    identical(transition_monitor_counts, c(2L, 1L, 2L, 2L, 1L, 2L, 3L, 1L))
)

# ordinary hours where every group has at least one monitor reporting, keeps hour-by-hour comparisons balanced
groups_per_pollutant <- site_set_counts %>%
  filter(site_set == "Main") %>%
  count(pollutant, name = "n_groups")

same_hour_coverage <- ordinary_site_sets %>%
  distinct(site_set, pollutant, site_group, datetime_utc) %>%
  count(site_set, pollutant, datetime_utc, name = "groups_reporting") %>%
  inner_join(groups_per_pollutant, by = "pollutant", relationship = "many-to-one") %>%
  summarise(hours_every_group = sum(groups_reporting == n_groups), .by = c(site_set, pollutant)) %>%
  mutate(pct_every_group = round(100 * hours_every_group / possible_hours, 1)) %>%
  arrange(site_set, pollutant)

print(same_hour_coverage)

main_same_hour <- same_hour_coverage %>%
  filter(site_set == "Main")

main_coverage_floor <- floor(min(main_same_hour$pct_every_group))

lowest_same_hour <- same_hour_coverage %>%
  slice_min(pct_every_group, n = 1, with_ties = FALSE)

stopifnot(
  "In the main set every group reports together in at least 95% of hours" = all(main_same_hour$pct_every_group >= 95),
  "Every check keeps every group together in at least 85% of hours" = all(same_hour_coverage$pct_every_group >= 85),
  "The transition check is the thinnest, since Bayland Park alone carries Houston other" =
    lowest_same_hour$site_set == "Without the transition band"
)

hour_funnel <- hourly %>%
  summarise(
    n_monitors = n_distinct(site_id),
    all_hours = n(),
    valid_day_hours = sum(is_valid_day),
    ordinary_hours = sum(is_ordinary_hour),
    .by = c(pollutant, site_group)
  ) %>%
  arrange(pollutant, site_group)

print(hour_funnel)

funnel_totals <- hour_funnel %>%
  summarise(across(c(all_hours, valid_day_hours, ordinary_hours), sum))

print(funnel_totals)

stopifnot(
  "The funnel starts from all 661,545 pollutant-hours" = funnel_totals$all_hours == nrow(hourly_case_study),
  "Each rule keeps fewer hours than the one before" =
    funnel_totals$valid_day_hours <= funnel_totals$all_hours &&
    funnel_totals$ordinary_hours <= funnel_totals$valid_day_hours
)

short_site_name <- function(local_site_name) {
  local_site_name %>%
    str_remove("^Houston (?!East$)") %>%
    str_remove(" Airport Executive$")
}

pollutant_months <- hourly %>%
  mutate(month_start = floor_date(date_local, "month")) %>%
  mutate(layer = as.character(pollutant)) %>%
  count(layer, site_id, local_site_name, site_group, month_start, name = "n_hours")

coverage_tiles <- pollutant_months %>%
  mutate(layer = factor(layer, levels = hourly_pollutants)) %>%
  mutate(month_days = unname(days_in_month(month_start))) %>%
  mutate(month_mid = month_start + month_days / 2) %>%
  mutate(share = n_hours / (24 * month_days)) %>%
  mutate(is_covered = share >= covered_month_share) %>%
  mutate(group_colour = unname(site_group_colours[as.character(site_group)])) %>%
  mutate(tile_colour = if_else(is_covered, group_colour, chart_fills[["other"]])) %>%
  mutate(short_name = short_site_name(local_site_name))

coverage_rows <- coverage_tiles %>%
  distinct(layer, site_group, short_name, site_id) %>%
  arrange(layer, site_group, short_name) %>%
  mutate(row_key = str_c(layer, "|", short_name)) %>%
  mutate(row_key = factor(row_key, levels = rev(row_key)))

coverage_tiles <- coverage_tiles %>%
  inner_join(select(coverage_rows, layer, site_id, row_key), by = c("layer", "site_id"), relationship = "many-to-one")

relocation_date <- relocation_starts$relocated_from[1]

relocation_site <- relocation_starts$site_id[1]

coverage_marks <- bind_rows(
  transmute(method_change_starts, layer = as.character(pollutant), site_id, mark_date = method_change_from, mark_colour = chart_ink[["primary"]]),
  tibble(layer = hourly_pollutants, site_id = relocation_site, mark_date = relocation_date, mark_colour = chart_fills[["accent"]])
) %>%
  mutate(layer = factor(layer, levels = hourly_pollutants)) %>%
  inner_join(select(coverage_rows, layer, site_id, row_key), by = c("layer", "site_id"), relationship = "many-to-one")

stopifnot(
  "16 coverage rows: 6 ozone, 6 NO2 and 4 SO2" =
    nrow(coverage_rows) == 16 && identical(as.integer(table(coverage_rows$layer)), c(6L, 6L, 4L)),
  "Every mark sits on a coverage row" = nrow(coverage_marks) == 1 + 3,
  "No month holds more hours than it has" = all(coverage_tiles$share <= 1)
)

coverage_panel <- ggplot(coverage_tiles) +
  geom_tile(aes(x = month_mid, y = row_key, width = month_days, fill = tile_colour), height = 0.72) +
  geom_point(data = coverage_marks, aes(mark_date, row_key, colour = mark_colour), shape = "|", size = 2.6) +
  facet_grid(layer ~ ., scales = "free_y", space = "free_y", labeller = as_labeller(pretty_text)) +
  scale_fill_identity() +
  scale_colour_identity() +
  scale_x_date(
    limits = c(study_start, study_end + 1), breaks = make_date(study_years, 1, 1), labels = \(x) year(x),
    expand = expansion(mult = 0.01)
  ) +
  scale_y_discrete(labels = \(row_keys) str_remove(row_keys, "^[^|]*\\|")) +
  labs(title = "Coverage by month", subtitle = "Months with data from each monitor", x = NULL, y = NULL) +
  theme_paper() +
  theme(
    panel.grid.major.y = element_blank(),
    panel.grid.major.x = element_line(colour = chart_ink[["grid"]], linewidth = 0.25),
    panel.spacing = unit(5, "pt"),
    axis.text.y = element_text(family = chart_fonts[["text"]], colour = chart_ink[["secondary"]], size = 6.3),
    strip.text.y = element_text(
      angle = 0, hjust = 0, family = chart_fonts[["mono"]], colour = chart_ink[["secondary"]], size = chart_sizes[["axis"]],
      margin = margin(l = 5)
    )
  )

stopifnot(
  "Every group reports together in at least the share the title gives" = all(main_same_hour$pct_every_group >= main_coverage_floor)
)

coverage_figure <- tagged_figure(
  list(coverage_panel),
  tribble(
    ~mark,    ~colour,                                      ~label,                          ~row,
    "square", site_group_colours[["Houston Ship Channel"]], "Ship Channel",                  1,
    "square", site_group_colours[["Houston other"]],        "Houston other",                 1,
    "square", site_group_colours[["Dallas-Fort Worth"]],    "Dallas-Fort Worth",             1,
    "square", chart_fills[["other"]],                       "Month under 75% of hours",         2,
    "tick",   chart_ink[["primary"]],                       "Method change",                 2,
    "tick",   chart_fills[["accent"]],                      "Deer Park #2 move",             2
  ),
  source_note = sprintf("Source: EPA AQS hourly data, %s to %s.", min(study_years), max(study_years)),
  ncol = 1
)

dir.create(figures_dir, recursive = TRUE, showWarnings = FALSE)

save_figure(coverage_figure, "2c.01_coverage.png", 4.8)

# inventory saved now as a CSV so u can open it while building later sections
inventory_records <- list(
  case_study_hourly_inventory = hourly_inventory
)

save_records(inventory_records, records_dir)

inventory_dictionary <- tribble(
  ~table,                        ~column,                      ~description,
  "case_study_hourly_inventory", "site_group",                 "Case-study group: Houston Ship Channel, Houston other or Dallas-Fort Worth",
  "case_study_hourly_inventory", "region",                     "Houston or Dallas-Fort Worth",
  "case_study_hourly_inventory", "site_id",                    "AQS site ID: state-county-site",
  "case_study_hourly_inventory", "local_site_name",            "Site name given by the reporting agency",
  "case_study_hourly_inventory", "pollutant",                  "Ozone, NO2 or SO2",
  "case_study_hourly_inventory", "km_to_channel",              "Distance to the land-cut Ship Channel in km, from 1b; NA in Dallas-Fort Worth",
  "case_study_hourly_inventory", "distance_band",              "Within 7.5 km, 7.5 to 15 km or Over 15 km from the channel; NA in Dallas-Fort Worth",
  "case_study_hourly_inventory", "in_transition_band",         "TRUE for Houston other sites 7.5 to 15 km from the channel; left out in one check",
  "case_study_hourly_inventory", "left_out_in_checks",         "The 2c checks that leave out this monitor or some of its hours; NA when none",
  "case_study_hourly_inventory", "method_codes",               "AQS method codes the monitor reported under",
  "case_study_hourly_inventory", "method_change_from",         "First day on the new method (Harvard Street NO2); NA when the method never changed",
  "case_study_hourly_inventory", "relocated_from",             "First day after the Deer Park #2 move; NA at other sites",
  "case_study_hourly_inventory", "first_hour",                 "First hour with data, local standard time (UTC-6)",
  "case_study_hourly_inventory", "last_hour",                  "Last hour with data, local standard time (UTC-6)",
  "case_study_hourly_inventory", "n_hours",                    "Hours with data",
  "case_study_hourly_inventory", "pct_hours",                  "Hours with data as a share of the 43,824 study hours",
  "case_study_hourly_inventory", "pct_hours_2021",             "Hours with data as a share of the hours in 2021",
  "case_study_hourly_inventory", "pct_hours_2022",             "Hours with data as a share of the hours in 2022",
  "case_study_hourly_inventory", "pct_hours_2023",             "Hours with data as a share of the hours in 2023",
  "case_study_hourly_inventory", "pct_hours_2024",             "Hours with data as a share of the hours in 2024",
  "case_study_hourly_inventory", "pct_hours_2025",             "Hours with data as a share of the hours in 2025",
  "case_study_hourly_inventory", "n_valid_day_hours",          "Hours on valid days: 13 of 17 8-hour means for ozone, 18 of 24 hours for NO2 and SO2",
  "case_study_hourly_inventory", "n_event_hours",              "Hours during Winter Storm Uri or Hurricane Beryl",
  "case_study_hourly_inventory", "n_wildfire_hours",           "Hours with the RT wildfire qualifier",
  "case_study_hourly_inventory", "n_ordinary_hours",           "Valid-day hours outside Uri, Beryl and wildfire flags; the hours 2c analyses",
  "case_study_hourly_inventory", "pct_ordinary_hours",         "Ordinary hours as a share of the 43,824 study hours",
  "case_study_hourly_inventory", "n_holiday_hours",            "Hours on the three holidays left out of weekend comparisons",
  "case_study_hourly_inventory", "n_post_method_change_hours", "Hours after the Harvard Street NO2 method change (is_post_method_change)",
  "case_study_hourly_inventory", "n_post_relocation_hours",    "Hours after the Deer Park #2 move (is_post_relocation)",
  "case_study_hourly_inventory", "pct_below_mdl",              "Share of hours below the method detection limit"
)

inventory_dictionary <- document_tables(inventory_records, inventory_dictionary)

replace_own_rows(inventory_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))



# 2. DAILY CYCLES: OZONE AND NO2 ----
# ozone + NO2 by hour on ordinary hours. a group's value at an hour = mean of its sites' means, so each
# site counts the same
cycle_hours <- hourly %>%
  filter(is_ordinary_hour, pollutant %in% cycle_pollutants) %>%
  mutate(pollutant = factor(as.character(pollutant), levels = cycle_pollutants)) %>%
  select(
    pollutant, site_group, site_id, datetime_utc, date_local, hour_local, season, is_weekend, is_weekday_holiday,
    in_transition_band, is_post_method_change, is_post_relocation, value_ppb
  )

cycle_monitor_hours <- cycle_hours %>%
  count(pollutant, site_group, site_id, hour_local)

stopifnot(
  "Two sites per group for ozone and for NO2" = all(count(distinct(cycle_hours, pollutant, site_group, site_id), pollutant, site_group)$n == 2),
  "Every monitor has all 24 hours of the day" = all(count(cycle_monitor_hours, pollutant, site_id)$n == 24),
  "Every monitor has at least 1,000 ordinary hours at each hour of the day" = min(cycle_monitor_hours$n) >= 1000,
  "No missing values" = !anyNA(cycle_hours$value_ppb)
)

cycle_site_sets <- hourly_site_sets(cycle_hours)

# each check only removes hours, so one that keeps every main hour of a pollutant changes nothing and gets dropped
# for that pollutant (ozone has no method change)
unchanged_cycle_sets <- cycle_site_sets %>%
  count(site_set, pollutant) %>%
  mutate(is_unchanged = site_set != "Main" & n == n[site_set == "Main"], .by = pollutant) %>%
  filter(is_unchanged)

print(unchanged_cycle_sets)

cycle_site_sets <- cycle_site_sets %>%
  anti_join(unchanged_cycle_sets, by = c("site_set", "pollutant"))

stopifnot(
  "Only the method-change check leaves a pollutant unchanged, for ozone" =
    nrow(unchanged_cycle_sets) == 1 && unchanged_cycle_sets$pollutant == "Ozone" &&
    unchanged_cycle_sets$site_set == "Without hours after the method change"
)

season_levels <- c("All year", levels(cycle_hours$season))

site_hour_means <- bind_rows(
  cycle_site_sets %>%
    summarise(n_hours = n(), site_mean_ppb = mean(value_ppb), .by = c(site_set, pollutant, site_group, site_id, hour_local)) %>%
    mutate(season = "All year"),
  cycle_site_sets %>%
    summarise(n_hours = n(), site_mean_ppb = mean(value_ppb), .by = c(site_set, pollutant, site_group, site_id, season, hour_local)) %>%
    mutate(season = as.character(season))
) %>%
  mutate(season = factor(season, levels = season_levels))

group_profiles <- site_hour_means %>%
  summarise(
    n_sites = n(),
    mean_ppb = mean(site_mean_ppb),
    low_site_ppb = min(site_mean_ppb),
    high_site_ppb = max(site_mean_ppb),
    .by = c(site_set, pollutant, season, site_group, hour_local)
  ) %>%
  arrange(site_set, pollutant, season, site_group, hour_local)

stopifnot(
  "24 hours for every set, pollutant, season and group" =
    all(count(group_profiles, site_set, pollutant, season, site_group)$n == 24),
  "The site band holds the group mean" =
    all(group_profiles$low_site_ppb <= group_profiles$mean_ppb & group_profiles$mean_ppb <= group_profiles$high_site_ppb)
)

peak_hours <- group_profiles %>%
  filter(site_set == "Main") %>%
  summarise(
    peak_hour = hour_local[which.max(mean_ppb)],
    peak_ppb = max(mean_ppb),
    low_hour = hour_local[which.min(mean_ppb)],
    low_ppb = min(mean_ppb),
    .by = c(pollutant, season, site_group)
  ) %>%
  mutate(daily_range_ppb = peak_ppb - low_ppb)

peak_hours %>%
  mutate(across(where(is.double), \(x) round(x, 1))) %>%
  print(n = Inf)

all_year_peaks <- peak_hours %>%
  filter(season == "All year")

stopifnot(
  "Over the year, ozone peaks in the afternoon window in every group" =
    all(all_year_peaks$peak_hour[all_year_peaks$pollutant == "Ozone"] %in% afternoon_hours),
  "Over the year, NO2 peaks in the morning window in every group" =
    all(all_year_peaks$peak_hour[all_year_peaks$pollutant == "NO2"] %in% morning_hours)
)

# ship channel minus houston other in the same hour, on hours both groups report. a group's value in an hour =
# mean of its sites reporting then
paired_gaps <- cycle_site_sets %>%
  filter(site_group != "Dallas-Fort Worth") %>%
  summarise(group_ppb = mean(value_ppb), .by = c(site_set, pollutant, site_group, datetime_utc, date_local, hour_local)) %>%
  mutate(site_group = if_else(site_group == "Houston Ship Channel", "ship_channel_ppb", "houston_other_ppb")) %>%
  pivot_wider(names_from = site_group, values_from = group_ppb) %>%
  filter(!is.na(ship_channel_ppb), !is.na(houston_other_ppb)) %>%
  mutate(gap_ppb = ship_channel_ppb - houston_other_ppb)

hour_gaps <- paired_gaps %>%
  summarise(n_paired_hours = n(), gap_ppb = mean(gap_ppb), .by = c(site_set, pollutant, hour_local)) %>%
  arrange(site_set, pollutant, hour_local)

# table of days (rows) x hours (cols). each resample builds a new 5 yrs from random 14-day runs
# of rows and takes the mean gap at each hour, the middle 95% of the 1,000 means is the range
hour_gap_ranges <- function(gaps) {
  gap_wide <- gaps %>%
    select(date_local, hour_local, gap_ppb) %>%
    pivot_wider(names_from = hour_local, values_from = gap_ppb, names_sort = TRUE) %>%
    arrange(date_local)
  gap_matrix <- as.matrix(select(gap_wide, -date_local))
  n_days <- nrow(gap_matrix)
  block_starts <- seq_len(n_days - bootstrap_block_days + 1)
  n_blocks <- ceiling(n_days / bootstrap_block_days)
  resampled_means <- vapply(seq_len(bootstrap_reps), \(rep) {
    picked <- sample(block_starts, n_blocks, replace = TRUE)
    rows <- as.vector(outer(seq_len(bootstrap_block_days) - 1, picked, `+`))[seq_len(n_days)]
    colMeans(gap_matrix[rows, , drop = FALSE], na.rm = TRUE)
  }, numeric(ncol(gap_matrix)))
  tibble(
    hour_local = as.integer(colnames(gap_matrix)),
    ci_low = apply(resampled_means, 1, quantile, 0.025, names = FALSE),
    ci_high = apply(resampled_means, 1, quantile, 0.975, names = FALSE)
  )
}

set.seed(bootstrap_seed)

gap_ranges <- bind_rows(lapply(cycle_pollutants, \(pollutant_name) {
  paired_gaps %>%
    filter(site_set == "Main", pollutant == pollutant_name) %>%
    hour_gap_ranges() %>%
    mutate(site_set = factor("Main", levels = hourly_check_levels), pollutant = factor(pollutant_name, levels = cycle_pollutants))
}))

hour_gaps <- hour_gaps %>%
  left_join(gap_ranges, by = c("site_set", "pollutant", "hour_local"), relationship = "one-to-one")

main_gaps <- hour_gaps %>%
  filter(site_set == "Main")

main_gaps %>%
  mutate(across(where(is.double), \(x) round(x, 2))) %>%
  print(n = Inf)

stopifnot(
  "24 paired hours of the day for every set and pollutant" = all(count(hour_gaps, site_set, pollutant)$n == 24),
  "Every main hour of the day has a 95% range around its gap" =
    !anyNA(main_gaps$ci_low) && all(main_gaps$ci_low <= main_gaps$gap_ppb & main_gaps$gap_ppb <= main_gaps$ci_high),
  "Every hour of the day rests on at least 1,000 paired hours" = min(hour_gaps$n_paired_hours) >= 1000
)

# weekend vs weekday at each hour, apr-oct with the 3 holidays dropped from both
weekend_profiles <- cycle_site_sets %>%
  filter(month(date_local) %in% weekend_months, !is_weekday_holiday) %>%
  summarise(
    n_weekday_hours = sum(!is_weekend),
    n_weekend_hours = sum(is_weekend),
    weekday_ppb = mean(value_ppb[!is_weekend]),
    weekend_ppb = mean(value_ppb[is_weekend]),
    .by = c(site_set, pollutant, site_group, site_id, hour_local)
  ) %>%
  summarise(
    n_sites = n(),
    min_weekend_hours = min(n_weekend_hours),
    weekday_ppb = mean(weekday_ppb),
    weekend_ppb = mean(weekend_ppb),
    .by = c(site_set, pollutant, site_group, hour_local)
  ) %>%
  mutate(weekend_ratio = weekend_ppb / weekday_ppb) %>%
  arrange(site_set, pollutant, site_group, hour_local)

morning_weekend <- weekend_profiles %>%
  filter(hour_local %in% morning_hours) %>%
  summarise(morning_weekend_ratio = mean(weekend_ppb) / mean(weekday_ppb), .by = c(site_set, pollutant, site_group))

morning_weekend %>%
  filter(site_set == "Main") %>%
  mutate(morning_weekend_ratio = round(morning_weekend_ratio, 3)) %>%
  print()

stopifnot(
  "Every site has at least 80 weekend hours at each hour of the day" = min(weekend_profiles$min_weekend_hours) >= 80,
  "Every site has at least 130 weekend hours at each hour of the day in the main set" =
    min(weekend_profiles$min_weekend_hours[weekend_profiles$site_set == "Main"]) >= 130,
  "Every weekend ratio is a finite number" = all(is.finite(weekend_profiles$weekend_ratio)),
  "Morning NO2 is lower on weekends in every group and check" =
    all(morning_weekend$morning_weekend_ratio[morning_weekend$pollutant == "NO2"] < 1)
)

cycle_checks <- hour_gaps %>%
  summarise(
    mean_gap_ppb = mean(gap_ppb),
    morning_gap_ppb = mean(gap_ppb[hour_local %in% morning_hours]),
    afternoon_gap_ppb = mean(gap_ppb[hour_local %in% afternoon_hours]),
    hours_ship_channel_higher = sum(gap_ppb > 0),
    .by = c(site_set, pollutant)
  ) %>%
  left_join(
    morning_weekend %>%
      mutate(site_group = str_c("weekend_ratio_", str_replace_all(str_to_lower(site_group), "[^a-z]+", "_"))) %>%
      pivot_wider(names_from = site_group, values_from = morning_weekend_ratio),
    by = c("site_set", "pollutant"),
    relationship = "one-to-one"
  ) %>%
  mutate(across(where(is.double), \(x) round(x, 3))) %>%
  arrange(pollutant, site_set)

print(cycle_checks, width = Inf)

main_ozone_gaps <- main_gaps %>%
  filter(pollutant == "Ozone")

main_no2_gaps <- main_gaps %>%
  filter(pollutant == "NO2")

widest_ozone_gap <- main_ozone_gaps %>%
  slice_min(gap_ppb, n = 1, with_ties = FALSE)

widest_no2_gap <- main_no2_gaps %>%
  slice_max(gap_ppb, n = 1, with_ties = FALSE)

stopifnot(
  "Ship Channel ozone is lower at all 24 hours, each 95% range below zero" = all(main_ozone_gaps$ci_high < 0),
  "Ship Channel NO2 is higher at all 24 hours, each 95% range above zero" = all(main_no2_gaps$ci_low > 0),
  "Both gaps are widest in the late afternoon" = all(c(widest_ozone_gap$hour_local, widest_no2_gap$hour_local) %in% 15:18),
  "Every check keeps both gaps at all 24 hours" =
    all(cycle_checks$hours_ship_channel_higher == if_else(cycle_checks$pollutant == "NO2", 24L, 0L)),
  "Morning NO2 falls least at the Ship Channel under every check" =
    all(cycle_checks$weekend_ratio_houston_ship_channel[cycle_checks$pollutant == "NO2"] >
      pmax(cycle_checks$weekend_ratio_houston_other, cycle_checks$weekend_ratio_dallas_fort_worth)[cycle_checks$pollutant == "NO2"])
)

hour_axis <- scale_x_continuous(breaks = seq(0, 18, 6), labels = \(x) sprintf("%02d:00", x), expand = expansion(mult = 0.02))

signed_labels <- function(x) {
  if_else(x > 0, str_c("+", x), minus_sign(as.character(x)))
}

zero_line_labels <- function(above, below) {
  edge_text(
    c(above, below), "right", 0, vjust = c(-0.7, 1.7),
    size = chart_sizes[["label"]] - 1.2, colour = chart_ink[["muted"]]
  )
}

main_profiles <- group_profiles %>%
  filter(site_set == "Main")

profile_panel <- function(pollutant_name, kicker) {
  ggplot(filter(main_profiles, pollutant == pollutant_name, season == "All year"), aes(hour_local, mean_ppb)) +
    geom_line(aes(colour = site_group), linewidth = 0.7) +
    scale_colour_manual(values = site_group_colours, guide = "none") +
    scale_y_continuous(limits = c(0, NA), expand = expansion(mult = c(0, 0.05))) +
    hour_axis +
    labs(title = kicker, subtitle = "Mean by hour of day (ppb)", x = NULL, y = NULL) +
    theme_paper()
}

gap_panel <- function(pollutant_name, kicker) {
  gaps <- filter(hour_gaps, pollutant == pollutant_name)
  ggplot(filter(gaps, site_set == "Main"), aes(hour_local, gap_ppb)) +
    geom_hline(yintercept = 0, colour = chart_ink[["primary"]], linewidth = 0.35) +
    geom_line(
      data = filter(gaps, site_set != "Main"), aes(group = site_set, linetype = site_set == "Without the transition band"),
      colour = chart_ink[["muted"]], linewidth = 0.35
    ) +
    geom_line(colour = site_group_colours[["Houston Ship Channel"]], linewidth = 0.8) +
    zero_line_labels("Ship Channel higher", "Ship Channel lower") +
    scale_linetype_manual(values = c(`TRUE` = "22", `FALSE` = "solid"), guide = "none") +
    scale_y_continuous(labels = signed_labels, expand = expansion(mult = 0.14)) +
    hour_axis +
    labs(title = kicker, subtitle = "Ship Channel minus Houston other (ppb)", x = NULL, y = NULL) +
    theme_paper()
}

cycle_figure <- tagged_figure(
  list(
    profile_panel("Ozone", panel_label(1, "Ozone")),
    profile_panel("NO2", panel_label(2, "NO2")),
    gap_panel("Ozone", panel_label(3, "Ozone gap")),
    gap_panel("NO2", panel_label(4, "NO2 gap"))
  ),
  bind_rows(
    tribble(
    ~mark,  ~colour,                                      ~label,              ~row,
    "line", site_group_colours[["Houston Ship Channel"]], "Ship Channel",      1,
    "line", site_group_colours[["Houston other"]],        "Houston other",     1,
    "line", site_group_colours[["Dallas-Fort Worth"]],    "Dallas-Fort Worth", 1
  ),
    tribble(
      ~mark,    ~colour,               ~label,                           ~row,
      "line",   chart_ink[["muted"]],  "(c), (d) Checks",                2,
      "dashed", chart_ink[["muted"]],  "Without Harvard Street",         2
    )
  ),
  source_note = sprintf(
    str_c(
      "Source: EPA AQS hourly data, %s to %s, ordinary hours, 2 sites per group, each group the mean of its sites; local standard time ",
      "(06:00 is 7 am daylight time). (c), (d) Every check keeps both gaps on the same side of zero at all hours."
    ),
    min(study_years), max(study_years)
  )
)

save_figure(cycle_figure, "2c.02_daily_cycles.png", 5.7)

main_morning_no2 <- morning_weekend %>%
  filter(site_set == "Main", pollutant == "NO2")

main_morning_ozone <- morning_weekend %>%
  filter(site_set == "Main", pollutant == "Ozone")

morning_no2_ratio <- function(group) {
  main_morning_no2$morning_weekend_ratio[main_morning_no2$site_group == group]
}

stopifnot(
  "Morning NO2 falls least on weekends at the Ship Channel" =
    morning_no2_ratio("Houston Ship Channel") == max(main_morning_no2$morning_weekend_ratio),
  "Morning ozone is higher on weekends in every group" = all(main_morning_ozone$morning_weekend_ratio > 1)
)

facet_strips <- theme(
  strip.text.x = element_text(family = chart_fonts[["mono"]], colour = chart_ink[["secondary"]], size = chart_sizes[["axis"]], hjust = 0),
  panel.spacing.x = unit(14, "pt")
)

season_panel <- function(pollutant_name, kicker) {
  ggplot(filter(main_profiles, pollutant == pollutant_name, season != "All year"), aes(hour_local, mean_ppb, colour = site_group)) +
    geom_line(linewidth = 0.6) +
    facet_grid(. ~ season, labeller = as_labeller(pretty_text)) +
    scale_colour_manual(values = site_group_colours, guide = "none") +
    scale_y_continuous(limits = c(0, NA), expand = expansion(mult = c(0, 0.05))) +
    hour_axis +
    labs(title = kicker, subtitle = "Mean by hour of day (ppb)", x = NULL, y = NULL) +
    theme_paper() +
    facet_strips
}

# shown as % higher/lower on weekends, easier to read than the ratio in the record. side
# labels only go in the NO2 panel bc ozone hugs the zero line most of the day, the lower one sits at the
# bottom of the panel under the evening lines
weekend_plot <- weekend_profiles %>%
  filter(site_set == "Main") %>%
  mutate(weekend_pct = 100 * (weekend_ratio - 1))

weekend_label_facet <- tibble(pollutant = factor("NO2", levels = cycle_pollutants))

weekend_panel <- ggplot(weekend_plot, aes(hour_local, weekend_pct, colour = site_group)) +
  annotate("rect", xmin = min(morning_hours) - 0.5, xmax = max(morning_hours) + 0.5, ymin = -Inf, ymax = Inf, fill = chart_fills[["band"]]) +
  geom_hline(yintercept = 0, colour = chart_ink[["primary"]], linewidth = 0.35) +
  geom_line(linewidth = 0.6) +
  edge_text(
    c("Higher on weekends", "Lower on weekends"), "right", list(0, "bottom"), vjust = c(-0.7, 0),
    size = chart_sizes[["label"]] - 1.2, colour = chart_ink[["muted"]], facet = weekend_label_facet
  ) +
  facet_grid(. ~ pollutant, labeller = as_labeller(pretty_text)) +
  scale_colour_manual(values = site_group_colours, guide = "none") +
  scale_y_continuous(labels = \(x) str_c(signed_labels(x), "%")) +
  hour_axis +
  labs(title = panel_label(3, "Weekend"), subtitle = "Weekend against weekday, April to October", x = NULL, y = NULL) +
  theme_paper() +
  facet_strips

season_weekend_figure <- tagged_figure(
  list(season_panel("Ozone", panel_label(1, "Ozone by season")), season_panel("NO2", panel_label(2, "NO2 by season")), weekend_panel),
  bind_rows(tribble(
    ~mark,  ~colour,                                      ~label,              ~row,
    "line", site_group_colours[["Houston Ship Channel"]], "Ship Channel",      1,
    "line", site_group_colours[["Houston other"]],        "Houston other",     1,
    "line", site_group_colours[["Dallas-Fort Worth"]],    "Dallas-Fort Worth", 1
  ), tibble(mark = "square", colour = chart_fills[["band"]], label = "(c) Morning window", row = 1)),
  source_note = sprintf(
    str_c(
      "Source: EPA AQS hourly data, %s to %s, ordinary hours, 2 sites per group, local standard time; winter is December to February. (c) ",
      "Weekend against weekday mean at each hour, April to October; Memorial Day, Independence Day and Labor Day left out."
    ),
    min(study_years), max(study_years)
  ),
  ncol = 1
)

save_figure(season_weekend_figure, "2c.03_season_weekend.png", 6.9)

site_names <- monitors %>%
  distinct(site_id, local_site_name)

site_profiles <- site_hour_means %>%
  filter(site_set == "Main") %>%
  left_join(site_names, by = "site_id", relationship = "many-to-one") %>%
  select(pollutant, season, site_group, site_id, local_site_name, hour_local, n_hours, mean_ppb = site_mean_ppb) %>%
  mutate(mean_ppb = round(mean_ppb, 2)) %>%
  arrange(pollutant, season, site_group, site_id, hour_local)

cycle_records <- list(
  case_study_hourly_site_profiles = site_profiles,
  case_study_hourly_group_profiles = mutate(group_profiles, across(c(mean_ppb, low_site_ppb, high_site_ppb), \(x) round(x, 2))),
  case_study_hourly_gaps = mutate(hour_gaps, across(c(gap_ppb, ci_low, ci_high), \(x) round(x, 2))),
  case_study_hourly_weekend = weekend_profiles %>%
    mutate(across(c(weekday_ppb, weekend_ppb), \(x) round(x, 2))) %>%
    mutate(weekend_ratio = round(weekend_ratio, 3)),
  case_study_hourly_cycle_checks = cycle_checks
)

stopifnot(
  "Site profiles: 12 monitors, 5 seasons, 24 hours" = nrow(site_profiles) == 12 * 5 * 24,
  "Group profiles: 7 set-pollutant pairs, 5 seasons, 3 groups, 24 hours" = nrow(group_profiles) == 7 * 5 * 3 * 24,
  "Checks: 3 sets for ozone and 4 for NO2" = nrow(cycle_checks) == 7
)

save_records(cycle_records, records_dir)

cycle_dictionary <- tribble(
  ~table,                             ~column,                     ~description,
  "case_study_hourly_site_profiles",  "pollutant",                 "Ozone or NO2",
  "case_study_hourly_site_profiles",  "season",                    "All year, or a meteorological season (winter is December to February)",
  "case_study_hourly_site_profiles",  "site_group",                "Case-study group: Houston Ship Channel, Houston other or Dallas-Fort Worth",
  "case_study_hourly_site_profiles",  "site_id",                   "AQS site ID: state-county-site",
  "case_study_hourly_site_profiles",  "local_site_name",           "Site name given by the reporting agency",
  "case_study_hourly_site_profiles",  "hour_local",                "Hour of day, local standard time (UTC-6); 6 is 7 am daylight time",
  "case_study_hourly_site_profiles",  "n_hours",                   "Ordinary hours behind the mean",
  "case_study_hourly_site_profiles",  "mean_ppb",                  "Mean of the ordinary hours, ppb",
  "case_study_hourly_group_profiles", "site_set",                  "Main or a check: transition band, method change, Deer Park #2 after its move",
  "case_study_hourly_group_profiles", "pollutant",                 "Ozone or NO2",
  "case_study_hourly_group_profiles", "season",                    "All year, or a meteorological season (winter is December to February)",
  "case_study_hourly_group_profiles", "site_group",                "Case-study group under that site set",
  "case_study_hourly_group_profiles", "hour_local",                "Hour of day, local standard time (UTC-6)",
  "case_study_hourly_group_profiles", "n_sites",                   "Sites in the group",
  "case_study_hourly_group_profiles", "mean_ppb",                  "Mean of the sites' means at that hour, each site weighted equally, ppb",
  "case_study_hourly_group_profiles", "low_site_ppb",              "Lowest site mean at that hour, ppb",
  "case_study_hourly_group_profiles", "high_site_ppb",             "Highest site mean at that hour, ppb",
  "case_study_hourly_gaps",           "site_set",                  "Main or a check: transition band, method change, Deer Park #2 after its move",
  "case_study_hourly_gaps",           "pollutant",                 "Ozone or NO2",
  "case_study_hourly_gaps",           "hour_local",                "Hour of day, local standard time (UTC-6)",
  "case_study_hourly_gaps",           "n_paired_hours",            "Hours when both groups report",
  "case_study_hourly_gaps",           "gap_ppb",                   "Mean Ship Channel minus Houston other in the same hour, ppb",
  "case_study_hourly_gaps",           "ci_low",                    "Lower end of the 95% range from the 14-day block bootstrap; NA for checks",
  "case_study_hourly_gaps",           "ci_high",                   "Upper end of the 95% range from the 14-day block bootstrap; NA for checks",
  "case_study_hourly_weekend",        "site_set",                  "Main or a check: transition band, method change, Deer Park #2 after its move",
  "case_study_hourly_weekend",        "pollutant",                 "Ozone or NO2",
  "case_study_hourly_weekend",        "site_group",                "Case-study group under that site set",
  "case_study_hourly_weekend",        "hour_local",                "Hour of day, local standard time (UTC-6)",
  "case_study_hourly_weekend",        "n_sites",                   "Sites in the group",
  "case_study_hourly_weekend",        "min_weekend_hours",         "Weekend hours at the group's thinnest site",
  "case_study_hourly_weekend",        "weekday_ppb",               "Mean of the sites' weekday means, April to October, three holidays left out, ppb",
  "case_study_hourly_weekend",        "weekend_ppb",               "Mean of the sites' Saturday and Sunday means, April to October, ppb",
  "case_study_hourly_weekend",        "weekend_ratio",             "weekend_ppb over weekday_ppb; below 1 means lower on weekends",
  "case_study_hourly_cycle_checks",   "site_set",                  "Main or a check: transition band, method change, Deer Park #2 after its move",
  "case_study_hourly_cycle_checks",   "pollutant",                 "Ozone or NO2",
  "case_study_hourly_cycle_checks",   "mean_gap_ppb",              "Ship Channel minus Houston other, mean of the 24 hourly gaps, ppb",
  "case_study_hourly_cycle_checks",   "morning_gap_ppb",           "The same gap averaged over 6 to 8 am local standard time, ppb",
  "case_study_hourly_cycle_checks",   "afternoon_gap_ppb",         "The same gap averaged over 12 to 4 pm local standard time, ppb",
  "case_study_hourly_cycle_checks",   "hours_ship_channel_higher", "Hours of the day, of 24, when the Ship Channel mean is higher",
  "case_study_hourly_cycle_checks",   "weekend_ratio_houston_ship_channel", "Ship Channel weekend over weekday mean, 6 to 8 am, April to October",
  "case_study_hourly_cycle_checks",   "weekend_ratio_houston_other",        "Houston other weekend over weekday mean, 6 to 8 am, April to October",
  "case_study_hourly_cycle_checks",   "weekend_ratio_dallas_fort_worth",    "Dallas-Fort Worth weekend over weekday mean, 6 to 8 am, April to October"
)

cycle_dictionary <- document_tables(cycle_records, cycle_dictionary)

replace_own_rows(cycle_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))

rm(cycle_site_sets)



# 3. OZONE AND NO2 TOGETHER (OX) ----
# NO from exhaust and stacks turns ozone into NO2 one for one (NO + O3 -> NO2 + O2), so ozone + NO2 (Ox) stays
# the same. if the ship channel's lower ozone came only from this, its Ox would match houston other's. Ox gets built per
# site and hour from hours when both pollutants are ordinary at that site
ox_measures <- c("Ozone", "NO2", "Ox")

ox_hours <- cycle_hours %>%
  pivot_wider(
    id_cols = c(site_group, site_id, datetime_utc, date_local, hour_local, season, in_transition_band),
    names_from = pollutant,
    values_from = c(value_ppb, is_post_method_change, is_post_relocation)
  ) %>%
  filter(!is.na(value_ppb_Ozone), !is.na(value_ppb_NO2)) %>%
  mutate(is_post_method_change = is_post_method_change_Ozone | is_post_method_change_NO2) %>%
  mutate(is_post_relocation = is_post_relocation_Ozone | is_post_relocation_NO2) %>%
  mutate(ozone_ppb = value_ppb_Ozone, no2_ppb = value_ppb_NO2) %>%
  mutate(ox_ppb = ozone_ppb + no2_ppb) %>%
  select(
    site_group, site_id, datetime_utc, date_local, hour_local, season, in_transition_band, is_post_method_change,
    is_post_relocation, ozone_ppb, no2_ppb, ox_ppb
  )

ox_site_summary <- ox_hours %>%
  summarise(
    n_paired_hours = n(),
    mean_ozone_ppb = mean(ozone_ppb),
    mean_no2_ppb = mean(no2_ppb),
    mean_ox_ppb = mean(ox_ppb),
    .by = c(site_group, site_id)
  ) %>%
  left_join(
    count(filter(cycle_hours, pollutant == "Ozone"), site_id, name = "n_ozone_hours"),
    by = "site_id", relationship = "one-to-one"
  ) %>%
  left_join(distinct(monitors, site_id, local_site_name), by = "site_id", relationship = "one-to-one") %>%
  mutate(pct_of_ozone_hours = round(100 * n_paired_hours / n_ozone_hours, 1)) %>%
  mutate(across(c(mean_ozone_ppb, mean_no2_ppb, mean_ox_ppb), \(x) round(x, 2))) %>%
  select(site_group, site_id, local_site_name, n_ozone_hours, n_paired_hours, pct_of_ozone_hours, mean_ozone_ppb, mean_no2_ppb, mean_ox_ppb) %>%
  arrange(site_group, local_site_name)

print(ox_site_summary, width = Inf)

stopifnot(
  "Every ozone site also measures NO2, so each group keeps two sites" = all(count(ox_site_summary, site_group)$n == 2),
  "Each site pairs at least 85% of its ozone hours with NO2" = all(ox_site_summary$pct_of_ozone_hours >= 85),
  "One row per site and hour" = !anyDuplicated(ox_hours[c("site_id", "datetime_utc")])
)

ox_long <- ox_hours %>%
  hourly_site_sets() %>%
  pivot_longer(c(ozone_ppb, no2_ppb, ox_ppb), names_to = "measure", values_to = "value_ppb") %>%
  mutate(measure = factor(measure, levels = c("ozone_ppb", "no2_ppb", "ox_ppb"), labels = ox_measures))

ox_site_hour_means <- bind_rows(
  ox_long %>%
    filter(measure == "Ox") %>%
    summarise(site_mean_ppb = mean(value_ppb), .by = c(site_set, site_group, site_id, hour_local)) %>%
    mutate(season = "All year"),
  ox_long %>%
    filter(measure == "Ox") %>%
    summarise(site_mean_ppb = mean(value_ppb), .by = c(site_set, site_group, site_id, season, hour_local)) %>%
    mutate(season = as.character(season))
) %>%
  mutate(season = factor(season, levels = season_levels))

ox_profiles <- ox_site_hour_means %>%
  summarise(
    n_sites = n(),
    mean_ox_ppb = mean(site_mean_ppb),
    low_site_ppb = min(site_mean_ppb),
    high_site_ppb = max(site_mean_ppb),
    .by = c(site_set, season, site_group, hour_local)
  ) %>%
  arrange(site_set, season, site_group, hour_local)

stopifnot(
  "24 hours for every set, season and group" = all(count(ox_profiles, site_set, season, site_group)$n == 24)
)

ox_paired_gaps <- ox_long %>%
  filter(site_group != "Dallas-Fort Worth") %>%
  summarise(group_ppb = mean(value_ppb), .by = c(site_set, measure, site_group, datetime_utc, date_local, hour_local, season)) %>%
  mutate(site_group = if_else(site_group == "Houston Ship Channel", "ship_channel_ppb", "houston_other_ppb")) %>%
  pivot_wider(names_from = site_group, values_from = group_ppb) %>%
  filter(!is.na(ship_channel_ppb), !is.na(houston_other_ppb)) %>%
  mutate(gap_ppb = ship_channel_ppb - houston_other_ppb)

ox_hour_gaps <- ox_paired_gaps %>%
  summarise(n_paired_hours = n(), gap_ppb = mean(gap_ppb), .by = c(site_set, measure, hour_local)) %>%
  arrange(site_set, measure, hour_local)

set.seed(bootstrap_seed)

ox_hour_ranges <- ox_paired_gaps %>%
  filter(site_set == "Main", measure == "Ox") %>%
  hour_gap_ranges() %>%
  mutate(site_set = factor("Main", levels = hourly_check_levels), measure = factor("Ox", levels = ox_measures))

ox_hour_gaps <- ox_hour_gaps %>%
  left_join(ox_hour_ranges, by = c("site_set", "measure", "hour_local"), relationship = "one-to-one")

ox_hour_gaps %>%
  filter(site_set == "Main") %>%
  select(measure, hour_local, gap_ppb) %>%
  pivot_wider(names_from = measure, values_from = gap_ppb) %>%
  mutate(across(where(is.double), \(x) round(x, 2))) %>%
  print(n = Inf)

stopifnot(
  "24 hours for every set and measure" = all(count(ox_hour_gaps, site_set, measure)$n == 24),
  "Every hour rests on at least 1,000 paired hours" = min(ox_hour_gaps$n_paired_hours) >= 1000
)

# each day's mean gap, then the mean over days for the year and each season. the 95% range resamples 14-day runs of
# days in date order, inside a season the runs can join the end of one year to the start of the next
block_mean_range <- function(x) {
  n_days <- length(x)
  block_starts <- seq_len(n_days - bootstrap_block_days + 1)
  n_blocks <- ceiling(n_days / bootstrap_block_days)
  resampled_means <- vapply(seq_len(bootstrap_reps), \(rep) {
    picked <- sample(block_starts, n_blocks, replace = TRUE)
    mean(x[as.vector(outer(seq_len(bootstrap_block_days) - 1, picked, `+`))][seq_len(n_days)])
  }, numeric(1))
  unname(quantile(resampled_means, c(0.025, 0.975)))
}

ox_day_gaps <- ox_paired_gaps %>%
  summarise(gap_ppb = mean(gap_ppb), .by = c(site_set, measure, season, date_local))

ox_season_days <- bind_rows(
  ox_day_gaps %>%
    mutate(season = "All year"),
  ox_day_gaps %>%
    mutate(season = as.character(season))
) %>%
  mutate(season = factor(season, levels = season_levels)) %>%
  arrange(site_set, measure, season, date_local)

ox_season_ranges <- ox_season_days %>%
  filter(site_set == "Main") %>%
  summarise(range = list(block_mean_range(gap_ppb)), .by = c(site_set, measure, season)) %>%
  mutate(ci_low = vapply(range, \(r) r[1], numeric(1))) %>%
  mutate(ci_high = vapply(range, \(r) r[2], numeric(1))) %>%
  select(-range)

ox_season_gaps <- ox_season_days %>%
  summarise(n_days = n(), gap_ppb = mean(gap_ppb), .by = c(site_set, measure, season)) %>%
  left_join(ox_season_ranges, by = c("site_set", "measure", "season"), relationship = "one-to-one") %>%
  arrange(site_set, measure, season)

# one row per check and season: the 3 gaps side by side + the share of the ozone gap that Ox closes
ox_checks <- ox_season_gaps %>%
  select(site_set, season, measure, n_days, gap_ppb, ci_low, ci_high) %>%
  mutate(measure = str_to_lower(measure)) %>%
  pivot_wider(names_from = measure, values_from = c(gap_ppb, ci_low, ci_high), names_glue = "{measure}_{.value}") %>%
  select(site_set, season, n_days, ozone_gap_ppb, no2_gap_ppb, ox_gap_ppb, ozone_ci_low, ozone_ci_high, ox_ci_low, ox_ci_high) %>%
  mutate(share_of_ozone_gap_closed = 1 - ox_gap_ppb / ozone_gap_ppb) %>%
  mutate(across(where(is.double), \(x) round(x, 3))) %>%
  arrange(season, site_set)

print(ox_checks, n = Inf, width = Inf)

main_ox <- ox_checks %>%
  filter(site_set == "Main")

ox_season <- function(season_name) {
  filter(main_ox, season == season_name)
}

year_checks <- ox_checks %>%
  filter(season == "All year")

winter_checks <- ox_checks %>%
  filter(season == "Winter")

transition_year <- year_checks %>%
  filter(site_set == "Without the transition band")

stopifnot(
  "One row per check and season" = nrow(ox_checks) == length(hourly_check_levels) * length(season_levels),
  "Over the year, Ship Channel ozone is lower and its NO2 higher" =
    ox_season("All year")$ozone_gap_ppb < 0 && ox_season("All year")$no2_gap_ppb > 0,
  "Every check keeps the ozone gap below zero over the year" = all(year_checks$ozone_gap_ppb < 0),
  "Every check has Ox closing at least half the ozone gap over the year" =
    all(year_checks$share_of_ozone_gap_closed >= 0.5),
  "In winter the main Ox gap's 95% range includes zero" =
    ox_season("Winter")$ox_ci_low < 0 && ox_season("Winter")$ox_ci_high > 0,
  "In winter every check has Ox closing at least 90% of the ozone gap" = all(winter_checks$share_of_ozone_gap_closed >= 0.9),
  "Without Harvard Street, Ox closes over 90% of the ozone gap over the year" =
    transition_year$share_of_ozone_gap_closed > 0.9
)

ox_gap_colours <- c(Ozone = chart_ink[["muted"]], NO2 = chart_ink[["muted"]], Ox = chart_fills[["accent"]])

ox_gap_lines <- c(Ozone = "solid", NO2 = "22", Ox = "solid")

ox_profile_panel <- ggplot(filter(ox_profiles, site_set == "Main", season == "All year"), aes(hour_local, mean_ox_ppb)) +
  geom_line(aes(colour = site_group), linewidth = 0.7) +
  scale_colour_manual(values = site_group_colours, guide = "none") +
  scale_y_continuous(limits = c(0, NA), expand = expansion(mult = c(0, 0.05))) +
  hour_axis +
  labs(title = panel_label(1, "Ox by hour"), subtitle = "Ox (ozone + NO2) by hour of day (ppb)", x = NULL, y = NULL) +
  theme_paper()

main_ox_hour_gaps <- ox_hour_gaps %>%
  filter(site_set == "Main")

ox_line_labels <- main_ox_hour_gaps %>%
  filter(hour_local == 2) %>%
  mutate(label = pretty_text(as.character(measure))) %>%
  mutate(vjust = if_else(measure == "Ozone", 1.9, -1))

ox_gap_panel <- ggplot(main_ox_hour_gaps, aes(hour_local, gap_ppb, colour = measure)) +
  geom_hline(yintercept = 0, colour = chart_ink[["primary"]], linewidth = 0.35) +
  geom_line(aes(linewidth = measure == "Ox", linetype = measure)) +
  geom_text(
    data = ox_line_labels, aes(label = label, vjust = vjust), hjust = 0.5,
    family = chart_fonts[["mono"]], size = (chart_sizes[["label"]] - 0.7) / .pt
  ) +
  zero_line_labels("Ship Channel higher", "Ship Channel lower") +
  scale_colour_manual(values = ox_gap_colours, guide = "none") +
  scale_linetype_manual(values = ox_gap_lines, guide = "none") +
  scale_linewidth_manual(values = c(`TRUE` = 0.8, `FALSE` = 0.5), guide = "none") +
  scale_y_continuous(labels = signed_labels) +
  hour_axis +
  labs(title = panel_label(2, "Gaps by hour"), subtitle = "Ship Channel minus Houston other (ppb)", x = NULL, y = NULL) +
  theme_paper()

# the grey line joins the ozone gap to the Ox gap, its length is the part of the ozone gap NO2 accounts for
ox_season_panel <- ggplot(main_ox, aes(x = season)) +
  geom_hline(yintercept = 0, colour = chart_ink[["primary"]], linewidth = 0.35) +
  geom_segment(aes(y = ozone_gap_ppb, yend = ox_gap_ppb), colour = chart_ink[["axis"]], linewidth = 0.6) +
  geom_point(aes(y = ozone_gap_ppb), colour = chart_ink[["muted"]], size = 1.8) +
  geom_point(aes(y = ox_gap_ppb), colour = chart_fills[["accent"]], size = 1.8) +
  zero_line_labels("Ship Channel higher", "Ship Channel lower") +
  scale_x_discrete(labels = \(x) str_to_sentence(str_remove(x, "^All "))) +
  scale_y_continuous(labels = signed_labels, expand = expansion(mult = c(0.05, 0.12))) +
  labs(title = panel_label(3, "By season"), subtitle = "Average gap by season (ppb)", x = NULL, y = NULL) +
  theme_paper()

check_labels <- c(
  "Main" = "Main",
  "Without the transition band" = "Without Harvard Street",
  "Without hours after the method change" = "Without method change",
  "Without Deer Park #2 after its move" = "Without Deer Park move"
)

check_rows <- ox_checks %>%
  filter(season == "All year") %>%
  mutate(check = factor(check_labels[as.character(site_set)], levels = rev(check_labels)))

ox_check_panel <- ggplot(check_rows, aes(y = check)) +
  geom_vline(xintercept = 0, colour = chart_ink[["primary"]], linewidth = 0.35) +
  geom_segment(aes(x = ozone_gap_ppb, xend = ox_gap_ppb, yend = check), colour = chart_ink[["axis"]], linewidth = 0.6) +
  geom_point(aes(x = ozone_gap_ppb), colour = chart_ink[["muted"]], size = 1.8) +
  geom_point(aes(x = ox_gap_ppb), colour = chart_fills[["accent"]], size = 1.8) +
  edge_text(
    as.character(check_rows$check), "left", as.integer(check_rows$check), vjust = -1.1,
    size = chart_sizes[["label"]] - 0.6, colour = chart_ink[["secondary"]]
  ) +
  geom_text(
    aes(x = ox_gap_ppb, label = sprintf("%.0f%%", 100 * share_of_ozone_gap_closed)), hjust = -0.5,
    family = chart_fonts[["mono"]], size = (chart_sizes[["label"]] - 0.7) / .pt, colour = chart_fills[["accent"]]
  ) +
  scale_x_continuous(labels = signed_labels, expand = expansion(mult = c(0.05, 0.15))) +
  scale_y_discrete(expand = expansion(add = c(0.4, 0.8))) +
  labs(title = panel_label(4, "Checks"), subtitle = "Share of the ozone gap NO2 accounts for", x = NULL, y = NULL) +
  theme_paper() +
  theme(
    panel.grid.major.y = element_blank(),
    panel.grid.major.x = element_line(colour = chart_ink[["grid"]], linewidth = 0.25),
    axis.text.y = element_blank()
  )

ox_figure <- tagged_figure(
  list(ox_profile_panel, ox_gap_panel, ox_season_panel, ox_check_panel),
  bind_rows(
    tribble(
    ~mark,  ~colour,                                      ~label,              ~row,
    "line", site_group_colours[["Houston Ship Channel"]], "Ship Channel",      1,
    "line", site_group_colours[["Houston other"]],        "Houston other",     1,
    "line", site_group_colours[["Dallas-Fort Worth"]],    "Dallas-Fort Worth", 1
  ),
    tribble(
      ~mark,   ~colour,                  ~label,      ~row,
      "point", chart_ink[["muted"]],     "Ozone gap", 1,
      "point", chart_fills[["accent"]],  "Ox gap",    1
    )
  ),
  source_note = sprintf(
    str_c(
      "Source: EPA AQS hourly data, %s to %s, ordinary hours with both pollutants at the same site, 2 sites per group, each group the ",
      "mean of its sites. (b) to (d) Same-hour gaps. Standard-method NO2 also counts some other nitrogen oxides."
    ),
    min(study_years), max(study_years)
  )
)

save_figure(ox_figure, "2c.04_ox.png", 5.7)

ox_records <- list(
  case_study_ox_sites = ox_site_summary,
  case_study_ox_profiles = mutate(ox_profiles, across(c(mean_ox_ppb, low_site_ppb, high_site_ppb), \(x) round(x, 2))),
  case_study_ox_hour_gaps = mutate(ox_hour_gaps, across(c(gap_ppb, ci_low, ci_high), \(x) round(x, 2))),
  case_study_ox_checks = ox_checks
)

stopifnot(
  "Ox profiles: 4 sets, 5 seasons, 3 groups, 24 hours" = nrow(ox_profiles) == 4 * 5 * 3 * 24,
  "Ox hour gaps: 4 sets, 3 measures, 24 hours" = nrow(ox_hour_gaps) == 4 * 3 * 24
)

save_records(ox_records, records_dir)

ox_dictionary <- tribble(
  ~table,                    ~column,                     ~description,
  "case_study_ox_sites",     "site_group",                "Case-study group: Houston Ship Channel, Houston other or Dallas-Fort Worth",
  "case_study_ox_sites",     "site_id",                   "AQS site ID: state-county-site",
  "case_study_ox_sites",     "local_site_name",           "Site name given by the reporting agency",
  "case_study_ox_sites",     "n_ozone_hours",             "Ordinary ozone hours",
  "case_study_ox_sites",     "n_paired_hours",            "Hours when ozone and NO2 are both ordinary at the site",
  "case_study_ox_sites",     "pct_of_ozone_hours",        "Paired hours as a share of the ordinary ozone hours",
  "case_study_ox_sites",     "mean_ozone_ppb",            "Mean ozone over the paired hours, ppb",
  "case_study_ox_sites",     "mean_no2_ppb",              "Mean NO2 over the paired hours, ppb",
  "case_study_ox_sites",     "mean_ox_ppb",               "Mean Ox (ozone + NO2) over the paired hours, ppb",
  "case_study_ox_profiles",  "site_set",                  "Main or a check: transition band, method change, Deer Park #2 after its move",
  "case_study_ox_profiles",  "season",                    "All year, or a meteorological season (winter is December to February)",
  "case_study_ox_profiles",  "site_group",                "Case-study group under that site set",
  "case_study_ox_profiles",  "hour_local",                "Hour of day, local standard time (UTC-6)",
  "case_study_ox_profiles",  "n_sites",                   "Sites in the group",
  "case_study_ox_profiles",  "mean_ox_ppb",               "Mean of the sites' mean Ox at that hour, each site weighted equally, ppb",
  "case_study_ox_profiles",  "low_site_ppb",              "Lowest site mean Ox at that hour, ppb",
  "case_study_ox_profiles",  "high_site_ppb",             "Highest site mean Ox at that hour, ppb",
  "case_study_ox_hour_gaps", "site_set",                  "Main or a check: transition band, method change, Deer Park #2 after its move",
  "case_study_ox_hour_gaps", "measure",                   "Ozone, NO2 or Ox, all on paired hours",
  "case_study_ox_hour_gaps", "hour_local",                "Hour of day, local standard time (UTC-6)",
  "case_study_ox_hour_gaps", "n_paired_hours",            "Hours when both groups report",
  "case_study_ox_hour_gaps", "gap_ppb",                   "Mean Ship Channel minus Houston other in the same hour, ppb",
  "case_study_ox_hour_gaps", "ci_low",                    "Lower end of the 95% range from the 14-day block bootstrap; Ox in the main set only",
  "case_study_ox_hour_gaps", "ci_high",                   "Upper end of the 95% range from the 14-day block bootstrap; Ox in the main set only",
  "case_study_ox_checks",    "site_set",                  "Main or a check: transition band, method change, Deer Park #2 after its move",
  "case_study_ox_checks",    "season",                    "All year, or a meteorological season (winter is December to February)",
  "case_study_ox_checks",    "n_days",                    "Days with at least one paired hour for both groups",
  "case_study_ox_checks",    "ozone_gap_ppb",             "Mean daily Ship Channel minus Houston other ozone, ppb",
  "case_study_ox_checks",    "no2_gap_ppb",               "Mean daily Ship Channel minus Houston other NO2, ppb",
  "case_study_ox_checks",    "ox_gap_ppb",                "Mean daily Ship Channel minus Houston other Ox, ppb",
  "case_study_ox_checks",    "ozone_ci_low",              "Lower end of the 95% range of the ozone gap; main set only",
  "case_study_ox_checks",    "ozone_ci_high",             "Upper end of the 95% range of the ozone gap; main set only",
  "case_study_ox_checks",    "ox_ci_low",                 "Lower end of the 95% range of the Ox gap; main set only",
  "case_study_ox_checks",    "ox_ci_high",                "Upper end of the 95% range of the Ox gap; main set only",
  "case_study_ox_checks",    "share_of_ozone_gap_closed", "1 minus the Ox gap over the ozone gap: the part of the ozone gap that NO2 accounts for"
)

ox_dictionary <- document_tables(ox_records, ox_dictionary)

replace_own_rows(ox_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))

rm(ox_long, ox_paired_gaps)



# 4. SO2 SPIKE HOURS ----
# SO2's under the MDL most hours so it's read through spike hours. rates are per 1,000 ordinary hours so
# sites with different coverage compare. each site is shown on its own bc houston other is just croquet
so2_hours <- hourly %>%
  filter(pollutant == "SO2", is_ordinary_hour) %>%
  mutate(short_name = short_site_name(local_site_name)) %>%
  mutate(is_spike = value_ppb >= so2_spike_ppb) %>%
  mutate(is_check_spike = value_ppb >= so2_check_spike_ppb) %>%
  select(
    site_group, site_id, short_name, datetime_utc, date_local, hour_local, in_transition_band, is_post_method_change,
    is_post_relocation, value_ppb, below_mdl, is_spike, is_check_spike
  )

so2_site_sets <- hourly_site_sets(so2_hours)

unchanged_so2_sets <- so2_site_sets %>%
  count(site_set) %>%
  filter(site_set != "Main", n == n[site_set == "Main"])

so2_site_sets <- so2_site_sets %>%
  anti_join(unchanged_so2_sets, by = "site_set")

stopifnot(
  "Three Ship Channel SO2 sites and Croquet" =
    identical(as.integer(table(distinct(so2_hours, site_group, site_id)$site_group)), c(3L, 1L, 0L)),
  "Only the Deer Park #2 check changes the SO2 hours" =
    setequal(unique(as.character(so2_site_sets$site_set)), c("Main", "Without Deer Park #2 after its move"))
)

# back-to-back spike hours at a site = one episode
so2_episodes <- so2_site_sets %>%
  filter(is_spike) %>%
  arrange(site_set, site_id, datetime_utc) %>%
  mutate(hours_since_last = as.numeric(difftime(datetime_utc, lag(datetime_utc), units = "hours")), .by = c(site_set, site_id)) %>%
  mutate(episode = cumsum(is.na(hours_since_last) | hours_since_last > 1), .by = c(site_set, site_id)) %>%
  summarise(episode_hours = n(), .by = c(site_set, site_id, episode))

# ship channel spike hours another ship channel site also has. few shared hours = separate local plumes
shared_spikes <- so2_site_sets %>%
  filter(site_group == "Houston Ship Channel", is_spike) %>%
  add_count(site_set, datetime_utc, name = "n_sites_spiking")

so2_spike_sites <- so2_site_sets %>%
  summarise(
    n_hours = n(),
    pct_below_mdl = round(100 * mean(below_mdl), 1),
    n_spike_hours = sum(is_spike),
    spike_rate_per_1000 = 1000 * mean(is_spike),
    n_spike_days = n_distinct(date_local[is_spike]),
    n_check_spike_hours = sum(is_check_spike),
    check_spike_rate_per_1000 = 1000 * mean(is_check_spike),
    max_ppb = max(value_ppb),
    pct_spikes_daytime = 100 * mean(hour_local[is_spike] %in% daytime_hours),
    .by = c(site_set, site_group, site_id, short_name)
  ) %>%
  left_join(
    summarise(so2_episodes, n_episodes = n(), median_episode_hours = median(episode_hours), max_episode_hours = max(episode_hours),
      .by = c(site_set, site_id)),
    by = c("site_set", "site_id"), relationship = "one-to-one"
  ) %>%
  left_join(
    summarise(shared_spikes, n_spike_hours_shared = sum(n_sites_spiking > 1), .by = c(site_set, site_id)),
    by = c("site_set", "site_id"), relationship = "one-to-one"
  ) %>%
  mutate(across(c(spike_rate_per_1000, check_spike_rate_per_1000, pct_spikes_daytime), \(x) round(x, 2))) %>%
  arrange(site_set, desc(spike_rate_per_1000))

main_spike_sites <- so2_spike_sites %>%
  filter(site_set == "Main")

check_rate_shift <- so2_spike_sites %>%
  filter(site_set != "Main") %>%
  inner_join(select(main_spike_sites, site_id, main_rate = spike_rate_per_1000), by = "site_id", relationship = "one-to-one") %>%
  mutate(shift_share = abs(spike_rate_per_1000 - main_rate) / main_rate)

stopifnot(
  "Every site has at least 20 spike hours" = all(main_spike_sites$n_spike_hours >= 20),
  "Every spike episode is counted once" = all(main_spike_sites$n_episodes <= main_spike_sites$n_spike_hours),
  "The Deer Park #2 check keeps every site's spike rate within 10% of the main rate" = all(check_rate_shift$shift_share <= 0.1)
)

main_shared_hours <- shared_spikes %>%
  filter(site_set == "Main") %>%
  distinct(datetime_utc, n_sites_spiking)

n_ship_channel_spike_hours <- nrow(main_shared_hours)

n_shared_spike_hours <- sum(main_shared_hours$n_sites_spiking > 1)

so2_spike_profiles <- so2_hours %>%
  summarise(n_hours = n(), n_spike_hours = sum(is_spike), .by = c(site_group, site_id, short_name, hour_local)) %>%
  mutate(spike_rate_per_1000 = 1000 * n_spike_hours / n_hours)

croquet_spikes <- main_spike_sites %>%
  filter(site_group == "Houston other")

stopifnot(
  "24 hours per site" = all(count(so2_spike_profiles, site_id)$n == 24),
  "Croquet spikes have the highest daytime share, at least 90%" =
    croquet_spikes$pct_spikes_daytime >= 90 && croquet_spikes$pct_spikes_daytime == max(main_spike_sites$pct_spikes_daytime),
  "Spikes are short: the median episode at every site is one hour" = all(main_spike_sites$median_episode_hours == 1),
  "Under 10% of Ship Channel spike hours are shared by two sites" =
    n_shared_spike_hours < 0.1 * n_ship_channel_spike_hours
)

# deer park #2 is the only site measuring SO2, ozone and NO2. on its spike hours each gas is compared with the spike-free
# mean at the same hour and month. more NO2 = the plume carries nitrogen oxides, less ozone at night would be
# the section 3 reaction (fresh NO eating ozone) inside the plume
plume_hours <- hourly %>%
  filter(site_id == relocation_site, is_ordinary_hour) %>%
  select(datetime_utc, date_local, hour_local, pollutant, value_ppb) %>%
  pivot_wider(names_from = pollutant, values_from = value_ppb) %>%
  filter(!is.na(SO2), !is.na(Ozone), !is.na(NO2)) %>%
  mutate(Ox = Ozone + NO2) %>%
  mutate(is_spike = SO2 >= so2_spike_ppb) %>%
  mutate(month = month(date_local)) %>%
  mutate(period = if_else(hour_local %in% daytime_hours, "Day, 9 am to 6 pm", "Night and morning"))

plume_normal <- plume_hours %>%
  filter(!is_spike) %>%
  summarise(across(c(Ozone, NO2, Ox), mean, .names = "normal_{.col}"), n_normal_hours = n(), .by = c(hour_local, month))

plume_spikes <- plume_hours %>%
  filter(is_spike) %>%
  arrange(datetime_utc) %>%
  mutate(episode = cumsum(is.na(lag(datetime_utc)) | as.numeric(difftime(datetime_utc, lag(datetime_utc), units = "hours")) > 1)) %>%
  inner_join(plume_normal, by = c("hour_local", "month"), relationship = "many-to-one") %>%
  mutate(Ozone = Ozone - normal_Ozone, NO2 = NO2 - normal_NO2, Ox = Ox - normal_Ox) %>%
  select(datetime_utc, period, episode, Ozone, NO2, Ox, n_normal_hours) %>%
  pivot_longer(c(Ozone, NO2, Ox), names_to = "measure", values_to = "difference_ppb")

stopifnot(
  "Every spike hour has at least 50 spike-free hours at the same hour and month to compare with" = min(plume_spikes$n_normal_hours) >= 50
)

# 95% ranges resample whole episodes bc hours inside one plume are linked
episode_mean_range <- function(values, episodes) {
  by_episode <- split(values, episodes)
  resampled_means <- vapply(seq_len(bootstrap_reps), \(rep) {
    mean(unlist(by_episode[sample(names(by_episode), length(by_episode), replace = TRUE)]))
  }, numeric(1))
  unname(quantile(resampled_means, c(0.025, 0.975)))
}

set.seed(bootstrap_seed)

plume_test <- bind_rows(
  mutate(plume_spikes, period = "All hours"),
  plume_spikes
) %>%
  summarise(
    n_spike_hours = n(),
    n_episodes = n_distinct(episode),
    mean_difference_ppb = mean(difference_ppb),
    range = list(episode_mean_range(difference_ppb, episode)),
    .by = c(period, measure)
  ) %>%
  mutate(ci_low = vapply(range, \(r) r[1], numeric(1))) %>%
  mutate(ci_high = vapply(range, \(r) r[2], numeric(1))) %>%
  select(-range) %>%
  mutate(period = factor(period, levels = c("All hours", "Day, 9 am to 6 pm", "Night and morning"))) %>%
  mutate(measure = factor(measure, levels = ox_measures)) %>%
  arrange(period, measure) %>%
  mutate(across(c(mean_difference_ppb, ci_low, ci_high), \(x) round(x, 2)))

night_ozone <- filter(plume_test, period == "Night and morning", measure == "Ozone")

all_no2 <- filter(plume_test, period == "All hours", measure == "NO2")

stopifnot(
  "NO2 is higher on Deer Park #2 spike hours, range clear of zero" = all_no2$ci_low > 0,
  "Ozone is lower on night and morning spike hours" = night_ozone$mean_difference_ppb < 0
)

site_levels <- main_spike_sites$short_name

n_so2_sites <- length(site_levels)

so2_label_size <- (chart_sizes[["label"]] - 0.7) / .pt

hour_rates <- so2_spike_profiles %>%
  mutate(short_name = factor(short_name, levels = rev(site_levels)))

daytime_shares <- main_spike_sites %>%
  mutate(short_name = factor(short_name, levels = rev(site_levels))) %>%
  mutate(label = sprintf("%.0f%%", pct_spikes_daytime))

so2_hour_panel <- ggplot(hour_rates, aes(hour_local, short_name)) +
  geom_tile(aes(fill = spike_rate_per_1000), colour = "white", linewidth = 0.3) +
  annotate(
    "segment", x = min(daytime_hours) - 0.5, xend = max(daytime_hours) + 0.5, y = n_so2_sites + 0.62, yend = n_so2_sites + 0.62,
    colour = chart_ink[["secondary"]], linewidth = 0.4
  ) +
  annotate(
    "text", x = mean(daytime_hours), y = n_so2_sites + 0.62, label = "9 am to 6 pm", vjust = -0.6,
    family = chart_fonts[["mono"]], size = so2_label_size, colour = chart_ink[["secondary"]]
  ) +
  annotate(
    "text", x = 24.6, y = n_so2_sites + 0.62, label = "% by day", hjust = 0, vjust = -0.6,
    family = chart_fonts[["mono"]], size = so2_label_size, colour = chart_ink[["secondary"]]
  ) +
  geom_text(
    data = daytime_shares, aes(x = 24.6, label = label), hjust = 0,
    family = chart_fonts[["mono"]], size = so2_label_size, colour = chart_ink[["secondary"]]
  ) +
  scale_fill_gradient(
    low = "white", high = chart_fills[["accent"]], name = "Spike\nhours\nper 1,000",
    guide = guide_colourbar(title.position = "top", barwidth = unit(4, "pt"), barheight = unit(60, "pt"))
  ) +
  scale_x_continuous(breaks = seq(0, 18, 6), labels = \(x) sprintf("%02d:00", x), expand = expansion(add = c(0.6, 6.2))) +
  scale_y_discrete(expand = expansion(add = c(0.6, 1.3))) +
  labs(title = panel_label(1, "By hour of day"), subtitle = "When in the day each site spikes", x = NULL, y = NULL) +
  theme_paper() +
  theme(
    panel.grid.major = element_blank(),
    axis.text.y = element_text(family = chart_fonts[["text"]], colour = chart_ink[["secondary"]], size = 6.3),
    legend.position = "right",
    legend.direction = "vertical",
    legend.justification = "center",
    legend.title = element_text(family = chart_fonts[["mono"]], colour = chart_ink[["muted"]], size = chart_sizes[["axis"]] - 0.6),
    legend.text = element_text(family = chart_fonts[["mono"]], colour = chart_ink[["muted"]], size = chart_sizes[["axis"]] - 0.6),
    legend.margin = margin(0, 0, 0, 0),
    legend.box.spacing = unit(6, "pt")
  )

measure_labels <- c(Ozone = "Ozone", NO2 = "NO\u2082", Ox = "Ox (ozone + NO\u2082)")

period_labels <- c("Day, 9 am to 6 pm" = "Day", "Night and morning" = "Night")

plume_plot <- plume_test %>%
  filter(period != "All hours") %>%
  mutate(period = factor(as.character(period), levels = names(period_labels))) %>%
  mutate(measure = factor(measure, levels = rev(ox_measures))) %>%
  mutate(value_label = minus_sign(sprintf("%+.1f", mean_difference_ppb)))

so2_plume_panel <- ggplot(plume_plot, aes(mean_difference_ppb, measure)) +
  geom_vline(xintercept = 0, colour = chart_ink[["axis"]], linewidth = 0.4) +
  geom_point(size = 1.9, colour = chart_fills[["accent"]]) +
  geom_text(
    aes(label = value_label), vjust = -0.95,
    family = chart_fonts[["mono"]], size = so2_label_size, colour = chart_ink[["secondary"]]
  ) +
  facet_grid(. ~ period, labeller = as_labeller(period_labels)) +
  scale_x_continuous(breaks = c(-5, 0, 5, 10), labels = signed_labels, expand = expansion(mult = c(0.25, 0.2))) +
  scale_y_discrete(labels = measure_labels, expand = expansion(add = c(0.5, 0.8))) +
  labs(title = panel_label(2, "Deer Park #2 plumes"), subtitle = "In spike hours against a normal hour (ppb)", x = NULL, y = NULL) +
  theme_paper() +
  facet_strips +
  theme(
    panel.grid.major.y = element_blank(),
    panel.grid.major.x = element_line(colour = chart_ink[["grid"]], linewidth = 0.25),
    axis.text.y = element_text(family = chart_fonts[["text"]], colour = chart_ink[["secondary"]], size = 6.3)
  )

so2_figure <- tagged_figure(
  list(so2_hour_panel, so2_plume_panel),
  source_note = sprintf(
    str_c(
      "Source: EPA AQS hourly data, %s to %s. Spike: an hour at %s ppb or more (detection limit 2 ppb, 0.2 at Deer Park #2). ",
      "(b) Mean gap against the usual level at that hour and month."
    ),
    min(study_years), max(study_years), so2_spike_ppb
  )
)

save_figure(so2_figure, "2c.05_so2_spikes.png", 3)

so2_records <- list(
  case_study_so2_spike_sites = rename(so2_spike_sites, local_site_name = short_name),
  case_study_so2_spike_profiles = so2_spike_profiles %>%
    rename(local_site_name = short_name) %>%
    mutate(spike_rate_per_1000 = round(spike_rate_per_1000, 2)),
  case_study_so2_plume_test = plume_test
)

save_records(so2_records, records_dir)

so2_dictionary <- tribble(
  ~table,                          ~column,                     ~description,
  "case_study_so2_spike_sites",    "site_set",                  "Main or Without Deer Park #2 after its move (the only check that changes SO2 hours)",
  "case_study_so2_spike_sites",    "site_group",                "Case-study group: Houston Ship Channel or Houston other",
  "case_study_so2_spike_sites",    "site_id",                   "AQS site ID: state-county-site",
  "case_study_so2_spike_sites",    "local_site_name",           "Site name, shortened",
  "case_study_so2_spike_sites",    "n_hours",                   "Ordinary SO2 hours",
  "case_study_so2_spike_sites",    "pct_below_mdl",             "Share of hours below the method detection limit",
  "case_study_so2_spike_sites",    "n_spike_hours",             "Hours at or above 5 ppb",
  "case_study_so2_spike_sites",    "spike_rate_per_1000",       "Spike hours per 1,000 ordinary hours",
  "case_study_so2_spike_sites",    "n_spike_days",              "Days with at least one spike hour",
  "case_study_so2_spike_sites",    "n_check_spike_hours",       "Hours at or above 10 ppb (the check cutoff)",
  "case_study_so2_spike_sites",    "check_spike_rate_per_1000", "Hours at or above 10 ppb per 1,000 ordinary hours",
  "case_study_so2_spike_sites",    "max_ppb",                   "Highest ordinary hour, ppb",
  "case_study_so2_spike_sites",    "pct_spikes_daytime",        "Share of spike hours between 9 am and 6 pm, local standard time",
  "case_study_so2_spike_sites",    "n_episodes",                "Runs of consecutive spike hours",
  "case_study_so2_spike_sites",    "median_episode_hours",      "Median length of an episode, hours",
  "case_study_so2_spike_sites",    "max_episode_hours",         "Longest episode, hours",
  "case_study_so2_spike_sites",    "n_spike_hours_shared",      "Spike hours when another Ship Channel site also spiked; NA at Croquet",
  "case_study_so2_spike_profiles", "site_group",                "Case-study group: Houston Ship Channel or Houston other",
  "case_study_so2_spike_profiles", "site_id",                   "AQS site ID: state-county-site",
  "case_study_so2_spike_profiles", "local_site_name",           "Site name, shortened",
  "case_study_so2_spike_profiles", "hour_local",                "Hour of the day, 0 to 23, local standard time",
  "case_study_so2_spike_profiles", "n_hours",                   "Ordinary SO2 hours in that hour of the day",
  "case_study_so2_spike_profiles", "n_spike_hours",             "Hours at or above 5 ppb in that hour of the day",
  "case_study_so2_spike_profiles", "spike_rate_per_1000",       "Spike hours per 1,000 ordinary hours in that hour of the day",
  "case_study_so2_plume_test",     "period",                    "All hours, Day (9 am to 6 pm) or Night and morning, local standard time",
  "case_study_so2_plume_test",     "measure",                   "Ozone, NO2 or Ox (ozone + NO2) at Deer Park #2",
  "case_study_so2_plume_test",     "n_spike_hours",             "SO2 spike hours with ozone and NO2 also ordinary",
  "case_study_so2_plume_test",     "n_episodes",                "Runs of consecutive spike hours among them",
  "case_study_so2_plume_test",     "mean_difference_ppb",       "Mean on spike hours minus the spike-free mean at the same hour and month, ppb",
  "case_study_so2_plume_test",     "ci_low",                    "Lower end of the 95% range from resampling whole episodes",
  "case_study_so2_plume_test",     "ci_high",                   "Upper end of the 95% range from resampling whole episodes"
)

so2_dictionary <- document_tables(so2_records, so2_dictionary)

replace_own_rows(so2_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))

rm(so2_site_sets)



# 5. VALIDATE AND SAVE ----
# every headline 95% range redrawn with a 2nd seed, every headline finding under every check, and a final
# observed / expected / passed table
set.seed(bootstrap_check_seed)

seed_hour_gaps <- bind_rows(lapply(cycle_pollutants, \(pollutant_name) {
  paired_gaps %>%
    filter(site_set == "Main", pollutant == pollutant_name) %>%
    hour_gap_ranges() %>%
    rename(check_low = ci_low, check_high = ci_high) %>%
    mutate(pollutant = pollutant_name)
})) %>%
  inner_join(
    main_gaps %>%
      mutate(pollutant = as.character(pollutant)) %>%
      select(pollutant, hour_local, estimate = gap_ppb, ci_low, ci_high),
    by = c("pollutant", "hour_local"),
    relationship = "one-to-one"
  ) %>%
  mutate(finding_id = if_else(pollutant == "NO2", "R01", "R02"), item = str_c(pollutant, " at ", hour_local, ":00")) %>%
  select(finding_id, item, estimate, ci_low, ci_high, check_low, check_high)

seed_ox_seasons <- ox_season_days %>%
  filter(site_set == "Main", measure == "Ox", season %in% c("All year", "Winter")) %>%
  summarise(range = list(block_mean_range(gap_ppb)), .by = season) %>%
  mutate(check_low = vapply(range, \(r) r[1], numeric(1))) %>%
  mutate(check_high = vapply(range, \(r) r[2], numeric(1))) %>%
  inner_join(
    filter(main_ox, season %in% c("All year", "Winter")) %>%
      select(season, estimate = ox_gap_ppb, ci_low = ox_ci_low, ci_high = ox_ci_high),
    by = "season",
    relationship = "one-to-one"
  ) %>%
  mutate(finding_id = "R04", item = str_c("Ox gap, ", season)) %>%
  select(finding_id, item, estimate, ci_low, ci_high, check_low, check_high)

plume_no2 <- plume_spikes %>%
  filter(period %in% c("Day, 9 am to 6 pm", "Night and morning"), measure == "NO2")

plume_no2_check <- episode_mean_range(plume_no2$difference_ppb, plume_no2$episode)

seed_plume <- tibble(
  finding_id = "R06",
  item = "Deer Park #2 plume NO2",
  estimate = all_no2$mean_difference_ppb,
  ci_low = all_no2$ci_low,
  ci_high = all_no2$ci_high,
  check_low = plume_no2_check[1],
  check_high = plume_no2_check[2]
)

# a range keeps its verdict if it stays on the same side of zero
seed_check <- bind_rows(seed_hour_gaps, seed_ox_seasons, seed_plume) %>%
  mutate(main_verdict = case_when(ci_low > 0 ~ "Above", ci_high < 0 ~ "Below", .default = "Includes")) %>%
  mutate(check_verdict = case_when(check_low > 0 ~ "Above", check_high < 0 ~ "Below", .default = "Includes")) %>%
  mutate(verdict_changes = main_verdict != check_verdict) %>%
  mutate(largest_shift = pmax(abs(check_low - ci_low), abs(check_high - ci_high))) %>%
  mutate(shift_share = largest_shift / (ci_high - ci_low))

seed_check %>%
  summarise(n_ranges = n(), n_verdicts_changed = sum(verdict_changes), largest_shift_share = max(shift_share), .by = finding_id) %>%
  mutate(largest_shift_share = round(largest_shift_share, 3)) %>%
  print()

stopifnot(
  "Every redrawn range is complete" = !anyNA(seed_check$check_low) && !anyNA(seed_check$check_high),
  "48 hour gaps, 2 Ox seasons and 1 plume" = nrow(seed_check) == 48 + 2 + 1
)

# every headline finding under every check. a check that removes no hours a finding uses is left blank, it'd only
# repeat the main result
robustness_columns <- c(hourly_check_levels, "Second seed")

findings <- tribble(
  ~finding_id, ~figure, ~finding,
  "R01",       "2C.2",  "Ship Channel NO2 higher at every hour",
  "R02",       "2C.2",  "Ship Channel ozone lower at every hour",
  "R03",       "2C.3",  "Weekend NO2 falls least at the Ship Channel",
  "R04",       "2C.4",  "Ox closes at least half the ozone gap",
  "R05",       "2C.5",  "Croquet's SO2 spikes come by day",
  "R06",       "2C.5",  "Deer Park #2 plumes carry extra NO2"
)

seed_holds <- seed_check %>%
  summarise(holds = !any(verdict_changes) && all(shift_share <= bootstrap_seed_tolerance), .by = finding_id) %>%
  mutate(site_set = "Second seed")

robustness <- bind_rows(
  cycle_checks %>%
    filter(pollutant == "NO2") %>%
    transmute(finding_id = "R01", site_set = as.character(site_set), holds = hours_ship_channel_higher == 24),
  cycle_checks %>%
    filter(pollutant == "Ozone") %>%
    transmute(finding_id = "R02", site_set = as.character(site_set), holds = hours_ship_channel_higher == 0),
  cycle_checks %>%
    filter(pollutant == "NO2") %>%
    transmute(
      finding_id = "R03", site_set = as.character(site_set),
      holds = weekend_ratio_houston_ship_channel > pmax(weekend_ratio_houston_other, weekend_ratio_dallas_fort_worth)
    ),
  ox_checks %>%
    filter(season == "All year") %>%
    transmute(finding_id = "R04", site_set = as.character(site_set), holds = share_of_ozone_gap_closed >= 0.5),
  so2_spike_sites %>%
    filter(short_name == "Croquet") %>%
    transmute(finding_id = "R05", site_set = as.character(site_set), holds = pct_spikes_daytime >= 90),
  tibble(finding_id = "R06", site_set = "Main", holds = all_no2$ci_low > 0),
  seed_holds
) %>%
  complete(finding_id = findings$finding_id, site_set = robustness_columns) %>%
  inner_join(findings, by = "finding_id", relationship = "many-to-one") %>%
  mutate(result = case_when(is.na(holds) ~ "Does not apply", holds ~ "Holds", .default = "Fails")) %>%
  mutate(site_set = factor(site_set, levels = robustness_columns)) %>%
  select(finding_id, figure, finding, site_set, result) %>%
  arrange(finding_id, site_set)

robustness %>%
  select(finding_id, site_set, result) %>%
  pivot_wider(names_from = site_set, values_from = result) %>%
  print(width = Inf)

n_failing <- sum(robustness$result == "Fails")

stopifnot(
  "One row per finding and column" = nrow(robustness) == nrow(findings) * length(robustness_columns),
  "Every finding holds in the main set" = all(robustness$result[robustness$site_set == "Main"] == "Holds"),
  "Every finding holds under every check that applies" = n_failing == 0
)

duplicate_monitor_hours <- sum(duplicated(hourly_case_study[c("site_id", "pollutant", "datetime_utc")]))

houston_group_mismatches <- sum(as.character(houston_group_check$site_group) != houston_group_check$group_from_1b)

main_ranges <- bind_rows(
  transmute(main_gaps, estimate = gap_ppb, ci_low, ci_high),
  transmute(filter(ox_season_gaps, site_set == "Main"), estimate = gap_ppb, ci_low, ci_high),
  transmute(plume_test, estimate = mean_difference_ppb, ci_low, ci_high)
)

ranges_missing_estimate <- sum(main_ranges$estimate < main_ranges$ci_low - 1e-9 | main_ranges$estimate > main_ranges$ci_high + 1e-9)

figure_paths <- here("figures", "phase2", c(
  "2c.01_coverage.png", "2c.02_daily_cycles.png", "2c.03_season_weekend.png", "2c.04_ox.png", "2c.05_so2_spikes.png"
))

final_records <- list(
  case_study_hourly_seed_check = seed_check %>%
    inner_join(select(findings, finding_id, figure), by = "finding_id", relationship = "many-to-one") %>%
    select(finding_id, figure, item, estimate, ci_low, ci_high, check_low, check_high, main_verdict, check_verdict, verdict_changes, shift_share) %>%
    mutate(across(c(estimate, ci_low, ci_high, check_low, check_high), \(x) round(x, 3))) %>%
    mutate(shift_share = round(shift_share, 3)),
  case_study_hourly_robustness = mutate(robustness, site_set = as.character(site_set))
)

earlier_records <- c(inventory_records, cycle_records, ox_records, so2_records, final_records)

save_records(final_records, records_dir)

documented_tables <- read_csv(data_dictionary_path, col_types = cols(.default = col_character())) %>%
  distinct(table) %>%
  pull(table)

record_paths <- file.path(records_dir, str_c(names(earlier_records), ".csv"))

count_checks <- tribble(
  ~check,                                                            ~observed,                                   ~expected,
  "Pollutant-hours in hourly_case_study.rds against the manifest",   nrow(hourly_case_study),                     input_check$rows,
  "Duplicate monitor-hours",                                         duplicate_monitor_hours,                     0,
  "Houston sites whose group differs from 1b",                       houston_group_mismatches,                    0,
  "Ordinary hours (valid day, no Uri, Beryl or wildfire flag)",      funnel_totals$ordinary_hours,                649365,
  "Main-set hours with every group reporting, lowest share under 95%", sum(main_same_hour$pct_every_group < 95),  0,
  "Main 95% ranges that leave out their own estimate",               ranges_missing_estimate,                     0,
  "Second-seed ranges whose verdict changes",                        sum(seed_check$verdict_changes),             0,
  "Second-seed ranges whose ends move over 10% of their width",      sum(seed_check$shift_share > bootstrap_seed_tolerance), 0,
  "Finding and check pairs that fail",                               n_failing,                                   0,
  "2c figures on disk",                                              sum(file.exists(figure_paths)),              length(figure_paths),
  "Saved 2c tables without data dictionary rows (this table aside)", sum(!names(earlier_records) %in% c(documented_tables, names(final_records))), 0,
  "Saved 2c tables at or over the GitHub limit",                     sum(file.size(record_paths) / 2^20 >= github_limit_mib), 0
) %>%
  mutate(observed = as.character(observed)) %>%
  mutate(expected = as.character(expected))

text_checks <- tribble(
  ~check,                                                      ~observed,                                           ~expected,
  "Monitors and sites",                                        str_c(nrow(monitors), " monitors, ", n_distinct(monitors$site_id), " sites"), "16 monitors, 9 sites",
  "Main monitors per group: ozone, NO2, SO2",                  str_flatten(main_monitor_counts, collapse = "/"),    "2/2/2/2/2/2/3/1",
  "Houston other site in the transition band",                 str_flatten(transition_sites, collapse = ", "),       "48-201-0417"
)

case_study_hourly_validation <- bind_rows(count_checks, text_checks) %>%
  mutate(passed = observed == expected)

print(case_study_hourly_validation, n = Inf, width = Inf)

stopifnot("Every 2c validation check passed" = all(case_study_hourly_validation$passed))

# validation table gets saved last so it covers every other file
validation_records <- list(
  case_study_hourly_validation = case_study_hourly_validation
)

save_records(validation_records, records_dir)

final_dictionary <- tribble(
  ~table,                         ~column,           ~description,
  "case_study_hourly_seed_check", "finding_id",      "Finding the range supports, as in case_study_hourly_robustness",
  "case_study_hourly_seed_check", "figure",          "Figure that shows the finding",
  "case_study_hourly_seed_check", "item",            "The range: an hour of day, season, site or comparison",
  "case_study_hourly_seed_check", "estimate",        "The main estimate in ppb",
  "case_study_hourly_seed_check", "ci_low",          "Lower end of the main 95% range (seed 2026)",
  "case_study_hourly_seed_check", "ci_high",         "Upper end of the main 95% range (seed 2026)",
  "case_study_hourly_seed_check", "check_low",       "Lower end of the same range redrawn with seed 2027",
  "case_study_hourly_seed_check", "check_high",      "Upper end of the same range redrawn with seed 2027",
  "case_study_hourly_seed_check", "main_verdict",    "Above, Below or Includes zero, main range",
  "case_study_hourly_seed_check", "check_verdict",   "Above, Below or Includes zero, redrawn range",
  "case_study_hourly_seed_check", "verdict_changes", "TRUE when the redrawn range lands on a different side of zero",
  "case_study_hourly_seed_check", "shift_share",     "Largest move of either end as a share of the main range's width",
  "case_study_hourly_robustness", "finding_id",      "R01 to R06, one per headline finding",
  "case_study_hourly_robustness", "figure",          "Figure that shows the finding",
  "case_study_hourly_robustness", "finding",         "The finding in plain words",
  "case_study_hourly_robustness", "site_set",        "Main, one of the three data checks, or Second seed",
  "case_study_hourly_robustness", "result",          "Holds, Fails, or Does not apply (the check removes no hours the finding uses)",
  "case_study_hourly_validation", "check",           "What 2c section 5 checks: inputs, hour rules, 95% ranges, findings or saved files",
  "case_study_hourly_validation", "observed",        "Value found in this run",
  "case_study_hourly_validation", "expected",        "Value the check requires",
  "case_study_hourly_validation", "passed",          "TRUE when observed equals expected; the script stops otherwise"
)

final_dictionary <- document_tables(c(final_records, validation_records), final_dictionary)

replace_own_rows(final_dictionary, data_dictionary_path, key = "table", col_types = cols(.default = col_character()))

rm(paired_gaps)
