# Proposed ESP32 Protocol for Profiles and Closures

This is the proposed Arduino-side contract for adding schedule profiles, holidays, and vacations to SmartBell. The current Flutter planner saves these settings on the phone. Live schedules and manual Test Bell still use the existing commands.

## Transport and command results

Use the existing BLE service, RX/TX characteristics, JSON command envelope, multipart writes, and chunked responses. Clients should enable these commands only after firmware support is confirmed. A capability or protocol-version check should be agreed before adding automatic synchronization to the app.

List commands accept a nonnegative `offset` and a positive `limit` within the firmware’s supported page size. `count` is the total number of records and `nextOffset` points to the next page.

A successful mutation returns the affected ID and, for profile commands, the committed active profile ID. Return success only after the change has been persisted. Failures preserve the previous configuration. The error envelope includes the command, a stable error code, and a readable message.

```json
{"status":"error","cmd":"SET_ACTIVE_PROFILE","error":"PROFILE_DISABLED","message":"Enable the profile before selecting it","id":2}
```

## Schedule profiles

A profile owns its schedule definitions. Schedule IDs are unique within a profile, so a copy can retain the schedule IDs under its new profile ID.

| Command | Validation and behavior |
| --- | --- |
| `ADD_PROFILE` | Require a new positive profile ID, a name, and an enabled flag. Accept an empty schedule array. Adding or copying a profile leaves the active selection unchanged. |
| `UPDATE_PROFILE` | Require an existing profile ID and one or more editable fields. A supplied `schedules` array replaces the full list. Omitted fields retain their values. Disabling the active profile clears the active selection. |
| `DELETE_PROFILE` | Require an existing ID. Remove its schedule definitions and clear the active selection if it was selected. |
| `GET_PROFILES` | Return stored profiles and the active profile ID. Support `offset` and `limit` so large replies fit the BLE transfer capacity. Return `nextOffset: null` at the end. |
| `SET_ACTIVE_PROFILE` | Require an existing enabled profile ID, or `null` to clear the selection. An empty enabled profile can be selected. |

Profile IDs and schedule IDs are positive signed 32-bit integers. Require a trimmed name with 1–60 characters and allow an optional description of up to 200 characters. Each profile supports up to 20 schedules. Validate each schedule with the legacy schedule schema, including its weekday numbers, dates, time format, duration, and enabled flag. Confirm the overall profile capacity, storage budget, and UTF-8 byte limits on the ESP32 before publishing the firmware.

The examples show a request followed by its successful response.

```json
{"cmd":"ADD_PROFILE","id":2,"name":"Exam Schedule","description":"Shorter exam-day bells","enabled":true,"schedules":[{"id":1,"name":"Exam starts","type":"WEEKLY","days":[1,2,3,4,5],"time":"09:00","duration":3000,"enabled":true}]}
{"status":"success","cmd":"ADD_PROFILE","id":2,"activeProfileId":null}
```

```json
{"cmd":"SET_ACTIVE_PROFILE","id":2}
{"status":"success","cmd":"SET_ACTIVE_PROFILE","id":2,"activeProfileId":2}
```

```json
{"cmd":"GET_PROFILES","offset":0,"limit":5}
{"status":"success","cmd":"GET_PROFILES","count":1,"nextOffset":null,"activeProfileId":2,"profiles":[{"id":2,"name":"Exam Schedule","description":"Shorter exam-day bells","enabled":true,"schedules":[{"id":1,"name":"Exam starts","type":"WEEKLY","days":[1,2,3,4,5],"time":"09:00","duration":3000,"enabled":true}]}]}
```

```json
{"cmd":"UPDATE_PROFILE","id":2,"name":"Revised Exam Schedule","enabled":false}
{"status":"success","cmd":"UPDATE_PROFILE","id":2,"activeProfileId":null}
```

```json
{"cmd":"DELETE_PROFILE","id":2}
{"status":"success","cmd":"DELETE_PROFILE","id":2,"activeProfileId":null}
```

## Holidays and vacations

Both kinds of closure use the holiday command family. A `HOLIDAY` contains one or more distinct dates, and the dates between selections remain ordinary days. A `VACATION` contains an inclusive range. Use the ESP32 RTC calendar and store dates as `YYYY-MM-DD` without a timezone. Allow overlaps and combine enabled closures.

| Command | Validation and behavior |
| --- | --- |
| `ADD_HOLIDAY` | Require a new ID, name, type, enabled flag, and valid dates for that type. |
| `UPDATE_HOLIDAY` | Require an existing ID and at least one field to change. If the type changes, require the complete dates for the new type and clear the old date fields. |
| `DELETE_HOLIDAY` | Require an existing ID. Remove the specified holiday or vacation. |
| `GET_HOLIDAYS` | Return both types. Support `offset` and `limit` and return `nextOffset: null` at the end. |

Closure IDs are positive signed 32-bit integers. Names and descriptions follow the profile text limits. Accept valid dates from 2000 through 2099. Require a nonempty `dates` array for holidays. For a vacation, require `startDate` and `endDate` with `endDate >= startDate`. Enforce a storage limit and return an explicit capacity error when exceeded.

```json
{"cmd":"ADD_HOLIDAY","id":1,"name":"Public Holiday","type":"HOLIDAY","dates":["2026-12-25","2027-02-15"],"enabled":true,"description":"Selected closure days"}
{"status":"success","cmd":"ADD_HOLIDAY","id":1}
```

```json
{"cmd":"ADD_HOLIDAY","id":2,"name":"Winter Vacation","type":"VACATION","startDate":"2026-12-20","endDate":"2027-01-05","enabled":true}
{"status":"success","cmd":"ADD_HOLIDAY","id":2}
```

```json
{"cmd":"UPDATE_HOLIDAY","id":2,"endDate":"2027-01-06","enabled":true}
{"status":"success","cmd":"UPDATE_HOLIDAY","id":2}
```

```json
{"cmd":"GET_HOLIDAYS","offset":0,"limit":5}
{"status":"success","cmd":"GET_HOLIDAYS","count":2,"nextOffset":null,"holidays":[{"id":1,"name":"Public Holiday","type":"HOLIDAY","dates":["2026-12-25","2027-02-15"],"enabled":true,"description":"Selected closure days"},{"id":2,"name":"Winter Vacation","type":"VACATION","startDate":"2026-12-20","endDate":"2027-01-06","enabled":true,"description":""}]}
```

```json
{"cmd":"DELETE_HOLIDAY","id":1}
{"status":"success","cmd":"DELETE_HOLIDAY","id":1}
```

## Firmware storage and scheduling

1. Add persistent storage for profiles, their schedules, the active profile ID, and closure records. Load and validate this configuration at boot and validate the entire proposed change before committing each mutation.
2. Define an explicit migration into profile-based scheduling. Keep existing schedule commands and JSON compatible. Devices using legacy scheduling should retain their existing automatic rings until profile-based scheduling is selected.
3. In profile mode, consider only enabled schedules in the enabled active profile. A cleared selection produces no automatic rings. Continue to evaluate recurrence and suppress duplicates using the RTC.
4. Check enabled closures before queuing or starting an automatic ring. Skip rings during a closure and discard any automated work that becomes ineligible. Normal evaluation resumes when the RTC date moves beyond the inclusive end date or to an unselected date. Skipped rings are not replayed.
5. Continue to allow manual Test Bell during a closure. Apply scheduling rules on the ESP32 while the phone is disconnected and after a power cycle.
6. Test reboot persistence, disabled entries, calendar boundaries, overlapping closures, profile switches, manual Test Bell during a closure, and responses at the BLE chunking limits.
