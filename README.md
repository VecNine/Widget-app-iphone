# WidgetNineHub (iOS)

Modularna aplikacja iOS (SwiftUI + WidgetKit, iOS 26/27) do tworzenia własnych widgetów wgrywanych lokalnie — z pierwszym modułem **„Przystanki”** opartym o oficjalne dane **ZTP Kraków** (autobusy MPK `_A`, Mobilis `_M`, tramwaje `_T` + dane LIVE GTFS-RT).

## Architektura (SOLID)

* `Packages/WidgetHubKit/` — lokalny pakiet Swift 6 bez zewnętrznych zależności:
  * `HubCore` — `WidgetModuleDescriptor`, `ModuleRegistry`, wersjonowany `HubConfiguration` (`JSONValue`), `HTTPClient`, `ModuleConfigStoring` (`UserDefaultsConfigStore`, `CloudflareKVConfigStore`).
  * `TransitDomain` — modele niezależne od miasta (`TransitCity`, `TransitStop`, `TransitLine`, `TransitDeparture`, `MonitoredStopSlot`), wąskie protokoły ISP (`StopCatalogProviding`, `LiveDepartureProviding`), `TransitProviderRegistry`, `MultiCityDepartureService` oraz bateryjny `TransitTimelinePolicyCalculator`.
  * `KrakowTransit` — implementacja ZTP Kraków: read-only `SQLite3` (`KrakowSQLiteRepository`), niskopamięciowy dekoder Protobuf (`ProtobufWireReader`, `GTFSRealtimeTripUpdateDecoder`), selektywne pobieranie `TripUpdates_*.pb` (`KrakowLiveFeedClient`) i `DepartureMergeEngine`.
  * `TransitUI` — współdzielona karta widgetu `TransitWidgetCardView` używana w podglądzie apki i w rozszerzeniu WidgetKit.
* `WidgetNineHub/WidgetNineHub/` — główna aplikacja SwiftUI (lista modułów `Active`/`Inactive`, panel kontroli „Przystanki”, wyszukiwarka przystanków z filtrem Autobusy/Tramwaje, wybór aktywnych linii, podgląd live co 30 s).
* `WidgetNineHub/WidgetNineHubExtension/` — widget `.systemMedium` (2 przystanki, 2–3 najbliższe odjazdy, minuty nad numerem linii, czerwona kropka dla danych LIVE, przycisk odświeżania `↻` przez `AppIntent`).
* `Tools/gtfs-builder/` — generator zindeksowanej bazy `WidgetNineHub/SharedResources/krakow_transit.sqlite` (odrzuca `shapes.txt`, łączy słupki autobusowe MPK+Mobilis po `stop_code`, rozdziela tramwaje).
* `Backend/config-worker/` — darmowy Cloudflare Worker + KV (~1 KB JSON z obsługą `ETag` / `304 Not Modified`) synchronizujący ustawienia między apką a widgetem na darmowym Apple ID bez App Groups.

## Szybki start

### 1. Wygeneruj / odśwież bazę rozkładów Krakowa
```bash
python3 Tools/gtfs-builder/build_krakow_db.py
```
Tworzy plik `WidgetNineHub/SharedResources/krakow_transit.sqlite` (zignorowany w Git, wbudowywany w apkę i widget).

### 2. Opcjonalnie: wdróż darmowy Cloudflare Worker (synchronizacja apka ↔ widget na darmowym Apple ID)
Instrukcja krok po kroku znajduje się w `Backend/config-worker/README.md`. Po wdrożeniu:
1. Skopiuj `WidgetNineHub/Config.example.xcconfig` → `WidgetNineHub/Config.local.xcconfig` (ignorowany przez Git) i wpisz swój URL oraz `API_TOKEN`.
2. W Xcode w ustawieniach projektu (*WidgetNineHub → Info → Configurations*) podepnij `Config.xcconfig` pod `Debug` i `Release`.

### 3. Otwórz projekt w Xcode i uruchom
Otwórz `WidgetNineHub/WidgetNineHub.xcodeproj`, wybierz swój iPhone (lub Symulator iOS) i kliknij **Run (`⌘R`)**.

## Uruchamianie testów

```bash
# Testy generatora GTFS SQLite (Python)
python3 -m unittest discover -s Tools/gtfs-builder -v

# Testy Cloudflare Worker (Node)
node --test Backend/config-worker/test/worker.test.mjs

# Testy pakietu Swift (HubCore, TransitDomain, KrakowTransit + realne dane ZTP)
swift test --package-path Packages/WidgetHubKit
```

## Jak dodać nowy moduł widgetu lub nowe miasto?
* **Nowe miasto:** zaimplementuj `TransitCityProvider` (`StopCatalogProviding & LiveDepartureProviding`) w nowym targecie i zarejestruj w `AppContainer` oraz `WidgetContainer` (zero zmian w UI).
* **Nowy moduł widgetu:** dodaj `WidgetModuleID` + `WidgetModuleDescriptor` w `AppContainer`, dopisz ekran kontroli w `ModuleListView.moduleControlPanel(for:)` i dodaj nowy `Widget` w `WidgetNineHubBundle`.
