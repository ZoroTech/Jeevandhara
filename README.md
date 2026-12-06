# jeevandhara

A new Flutter project.

## Online soil pH (SoilGrids)

Until a pH sensor is connected, the app can fetch an online soil pH
estimate for the farm location:

- Tap **Fetch online pH** on the soil data screen. The app uses the
  device location and queries the
  [ISRIC SoilGrids v2.0 REST API](https://rest.isric.org/soilgrids/v2.0/properties/query)
  (`property=phh2o`, `depth=0-5cm`, `value=mean`). No API key is needed.
- The dashboard shows where the displayed pH came from: **Online**,
  **Sensor**, or **Manual**, with the time it was fetched.
- A sensor reading always wins: once a real pH sensor is connected and
  `SoilPhService.saveSensorPh` stores a reading, it replaces the online
  value on the dashboard and in the crop model inputs.

Honest limits — shown in the app next to online values:

- The online value is a **250 m modelled estimate** for the area, not a
  laboratory measurement of the user's exact soil.
- SoilGrids 2.0 is a **2020 model release, not a live feed**, so the app
  shows the **fetch time**, never a fake "data updated" time.
- City/urban locations return no data (SoilGrids masks those pixels);
  the app asks the user to try a nearby farm area instead.
- The API is free (CC-BY 4.0, cite Poggio et al. 2021) with a fair-use
  limit of 5 calls/minute; the app only fetches when the user taps the
  button and caches the last successful reading for offline use.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Lab: Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Cookbook: Useful Flutter samples](https://docs.flutter.dev/cookbook)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
