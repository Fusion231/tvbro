/* Samsung presentation. Provider requests, identities, validation, persistence
 * and playback belong to the original Dart core and the platform. */
(function startTVBroUi() {
  'use strict';
  if (window.TVBroPlatformReady && !window.TVBroSamsungPlatform) {
    window.TVBroPlatformReady.then(startTVBroUi).catch(function () {
      var node = document.getElementById('app-status');
      if (node) {
        node.textContent = 'Could not open protected TV storage. Restart the app or update the TV software. / Nie można otworzyć chronionego magazynu TV. Uruchom aplikację ponownie lub zaktualizuj oprogramowanie telewizora.';
        node.setAttribute('role', 'alert');
      }
    });
    return;
  }
  var platform = window.TVBroSamsungPlatform, validation = window.TVBroPanelValidation;
  // Canonical dictionaries stay in the compiled Dart core; only TV-specific UI text lives here.
  var core = window.TVBroCanonical, uiLanguage = "en", staticUi = [];
  var canonicalMessages = JSON.parse(core.translationCatalog()), trustedUiKeys = Object.create(null);
  var uiMessages = {
    '7-day free trial': '7-dniowy okres próbny',
    'Try TVBro Premium': 'Wypróbuj TVBro Premium',
    'Your progress in the cloud': 'Twój postęp w chmurze',
    'Pick up where you left off': 'Wróć tam, gdzie skończyłeś',
    'Keep favorite channels handy': 'Ulubione kanały pod ręką',
    'Phone': 'Telefon',
    'Live sports': 'Sport na żywo',
    'Movie night': 'Kino wieczorem',
    'Premium benefits': 'Korzyści TVBro Premium',
    'TVBro Premium QR code': 'Kod QR do TVBro Premium',
    'I already have access': 'Mam już dostęp',
    'Enable TVBro Premium for this device in the panel under Devices.': 'Włącz TVBro Premium dla tego telewizora w sekcji Urządzenia w panelu.',
    'TVBro Premium is active on this device.': 'TVBro Premium jest aktywne na tym urządzeniu.',
    'TVBro Premium is not active on this device yet.': 'TVBro Premium nie jest jeszcze aktywne na tym urządzeniu.',
    'Could not refresh access. Try again.': 'Nie udało się odświeżyć dostępu. Spróbuj ponownie.',
    'If you activated TVBro Premium on this device, check access and return to playback.': 'Jeśli TVBro Premium jest aktywne na tym urządzeniu, sprawdź dostęp i wróć do oglądania.',
    "Cancelled.": "Anulowano.",
    "Could not perform this action.": "Nie udało się wykonać czynności.",
    "Details from your provider.": "Dane od dostawcy.",
    "Refresh details": "Odśwież szczegóły",
    "Could not refresh details.": "Nie udało się odświeżyć szczegółów.",
    "Details from your provider and saved metadata.": "Dane od dostawcy i zapisane metadane.",
    "Profile PIN": "PIN profilu",
    "Enter a 4-digit PIN.": "Wpisz 4 cyfry PIN-u.",
    "Enter the profile PIN to download playlists and settings.": "Wpisz PIN profilu, aby pobrać playlisty i ustawienia.",
    "Enter PIN and download": "Wpisz PIN i pobierz",
    "Download the selected profile to open its playlists.": "Pobierz wybrany profil, aby otworzyć jego playlisty.",
    "Download profile": "Pobierz profil",
    "Confirm": "Potwierdź",
    "Exit TVBro?": "Wyjść z TVBro?",
    "Do you want to close TVBro?": "Czy chcesz zamknąć TVBro?",
    "Could not change the setting.": "Nie można zmienić ustawienia.",
    "Help & connection": "Pomoc i połączenie",
    "Channels & EPG": "Kanały i EPG",
    "Profiles & data": "Profile i dane",
    "Help & information": "Pomoc i informacje",
    "Advanced settings": "Ustawienia zaawansowane",
    "Automatic sync": "Automatyczna synchronizacja",
    "Automatic sync requires Supporter on this device.": "Automatyczna synchronizacja wymaga Supportera na tym urządzeniu.",
    "Refresh access": "Odśwież dostęp",
    "Scan to open the TVBro Premium plans. After purchase, assign a place to this TV under Devices and refresh access here.": "Zeskanuj kod, aby otworzyć ofertę TVBro Premium. Po zakupie przypisz miejsce do tego telewizora w zakładce Urządzenia i odśwież tutaj dostęp.",
    "Assign a place to this device in the panel, then refresh access.": "Przypisz miejsce do tego urządzenia w panelu, a następnie odśwież dostęp.",
    "After 7 days, the trial becomes a paid annual subscription.": "Po 7 dniach okres próbny przejdzie w płatną subskrypcję roczną.",
    "Sign in with the account linked to this TV.": "Zaloguj się na konto połączone z tym telewizorem.",
    "Download this profile?": "Pobrać ten profil?",
    "Download playlists, favorites and settings from “{profile}” to this device.": "Pobierz playlisty, ulubione i ustawienia z profilu „{profile}” na to urządzenie.",
    "Downloaded “{profile}” from the panel.": "Pobrano profil „{profile}” z panelu.",
    "Uploaded to “{profile}” in the panel.": "Wysłano dane do profilu „{profile}” w panelu.",
    "Account panel QR code": "Kod QR do panelu konta",
    "TVBro sends provider requests directly from this TV.": "TVBro wysyła zapytania do dostawcy bezpośrednio z tego telewizora.",
    "On Titan OS, this TV version requires HTTPS. HTTP provider and media addresses are blocked before a request or playback.": "Na Titan OS ta wersja TV wymaga HTTPS. Adresy dostawcy i multimedia HTTP są blokowane przed wysłaniem zapytania lub odtworzeniem.",
    "The provider must allow TVBro to connect from this app. Ask them to enable access for TVBro.": "Dostawca musi zezwolić aplikacji TVBro na połączenie. Poproś go o włączenie dostępu dla TVBro.",
    "On native Samsung and LG apps, HTTP and required cookies or headers depend on the TV transport.": "W natywnych aplikacjach Samsung i LG obsługa HTTP, ciasteczek i wymaganych nagłówków zależy od transportu telewizora.",
    "TVBro does not automatically rewrite provider URLs or use a generic proxy. Stalker relay is used only when explicitly configured.": "TVBro nie zmienia automatycznie adresów dostawcy ani nie używa ogólnego serwera pośredniczącego. Przekazywanie Stalker działa tylko po osobnym skonfigurowaniu.",
    "This provider uses HTTP. This TV version needs HTTPS. Ask your provider for an HTTPS address or use TVBro on Android, Windows or Samsung.": "Dostawca używa HTTP. Ta wersja TV wymaga HTTPS. Poproś o adres HTTPS albo użyj TVBro na Androidzie, Windows lub Samsungu.",
    "Saved source data could not be moved safely. The source settings were not changed.": "Nie udało się bezpiecznie przenieść zapisanych danych źródła. Ustawienia źródła pozostały bez zmian.",
    "Done": "Gotowe",
    "Local profile": "Na telewizorze",
    "Choose a profile to manage.": "Wybierz profil, aby zmienić jego ustawienia.",
    "Preparing Demo…": "Przygotowywanie profilu demo…",
    "Could not prepare the Demo source.": "Nie udało się przygotować źródła demo.",
    "Rename profile": "Zmień nazwę profilu",
    "PIN (optional)": "PIN · opcjonalnie",
    "Could not save the profile.": "Nie udało się zapisać profilu.",
    "Rename": "Zmień nazwę",
    "Change or remove PIN": "Zmień lub usuń PIN",
    "Current PIN": "Obecny PIN",
    "New PIN (leave blank to remove)": "Nowy PIN · puste pole usuwa PIN",
    "Could not change the PIN.": "Nie udało się zmienić PIN-u.",
    "M3U playlist": "Lista M3U",
    "Source": "Źródło",
    "Connect and load channels": "Połącz i wczytaj kanały",
    "Save and open": "Zapisz i otwórz",
    "Source removed.": "Źródło usunięte.",
    "Loading source…": "Wczytywanie źródła…",
    "Live TV": "Telewizja na żywo",
    "Movies": "Filmy",
    "Series": "Seriale",
    "TV guide": "Program TV",
    "Preparing live TV…": "Przygotowywanie telewizji na żywo…",
    "Preparing movies…": "Przygotowywanie filmów…",
    "Preparing series…": "Przygotowywanie seriali…",
    "Saving your library…": "Zapisywanie biblioteki…",
    "Some sections could not be loaded: {sections}. Available sections remain usable.": "Nie udało się wczytać części biblioteki: {sections}. Dostępne sekcje są gotowe do użycia.",
    "Reading saved channel list…": "Odczytywanie zapisanej listy kanałów…",
    "Saving channel list…": "Zapisywanie listy kanałów…",
    "Could not save the channel list on this TV. It may need to download again next time.": "Nie udało się zapisać listy na telewizorze. Przy kolejnym uruchomieniu może być potrzebne ponowne pobranie.",
    "Loading cloud profiles…": "Wczytywanie profili z chmury…",
    "Preparing your library…": "Przygotowywanie biblioteki…",
    "Waiting for the source…": "Oczekiwanie na odpowiedź źródła…",
    "Downloading data…": "Pobieranie danych…",
    "Processing data…": "Przetwarzanie danych…",
    "Saving the library…": "Zapisywanie biblioteki…",
    "Waiting": "Oczekuje",
    "Ready": "Gotowe",
    "No items": "Brak pozycji",
    "Unavailable": "Niedostępne",
    "Back and edit source": "Wróć i popraw źródło",
    "Download again from panel": "Pobierz ponownie z panelu",
    "Could not download the profile.": "Nie udało się pobrać profilu.",
    "Changed the source in the panel? Download the updated profile and try again.": "Źródło zostało poprawione w panelu? Pobierz zaktualizowany profil i spróbuj ponownie.",
    "Preparing your profile…": "Przygotowywanie profilu…",
    "Saving your profile…": "Zapisywanie profilu…",
    "Connecting to source…": "Łączenie ze źródłem…",
    "Generating pairing code…": "Generowanie kodu parowania…",
    "Checking pairing…": "Sprawdzanie parowania…",
    "Downloading from panel…": "Pobieranie z panelu…",
    "Uploading to panel…": "Przesyłanie do panelu…",
    "Could not load the source.": "Nie udało się wczytać źródła.",
    "No channels, movies or series were found in this source.": "To źródło nie zwróciło kanałów TV, filmów ani seriali.",
    "Could not start the preview.": "Nie udało się uruchomić podglądu.",
    "Choose a channel to preview live TV.": "Wybierz kanał, aby uruchomić podgląd TV na żywo.",
    "OK — start preview": "OK — uruchom podgląd",
    "OK — open fullscreen": "OK — otwórz na pełnym ekranie",
    "Could not load TV guide.": "Nie można wczytać programu TV.",
    "No programme information for these channels.": "Brak informacji o programie dla tych kanałów.",
    "No channels match.": "Brak pasujących kanałów.",
    "Retry": "Ponów",
    "Retry details": "Ponów pobieranie szczegółów",
    "Video quality": "Jakość wideo",
    "Seeking to {position}": "Przewijanie do {position}",
    "Arrows — choose controls · OK — activate · Back — hide controls": "Strzałki — wybór przycisku · OK — wybierz · Wstecz — ukryj przyciski",
    "← / → — seek · ↑ / ↓ — controls · OK — controls · Back — return to TV": "← / → — przewijanie · ↑ / ↓ — przyciski · OK — przyciski · Wstecz — powrót do TV",
    "↑ / ↓ — browse channels · ← / → — controls · OK — show controls · Back — return to TV": "↑ / ↓ — wybór kanału · ← / → — przyciski · OK — pokaż przyciski · Wstecz — powrót do TV",
    "↑ / ↓ — browse channels · ← — channel list · → — previous channel · OK — show controls · Back — return to TV": "↑ / ↓ — wybór kanału · ← — lista kanałów · → — poprzedni kanał · OK — pokaż przyciski · Wstecz — powrót do TV",
    "{position} behind live": "{position} za transmisją na żywo",
    "Go live": "Przejdź do transmisji na żywo",
    "Recordings": "Nagrania",
    "Record selected channel": "Nagraj wybrany kanał",
    "Record live TV": "Nagraj TV na żywo",
    "Record this programme": "Nagraj ten program",
    "Schedule recording": "Zaplanuj nagranie",
    "Repeat weekly": "Powtarzaj co tydzień",
    "Weekly repeats require Supporter.": "Cotygodniowe powtarzanie wymaga Supportera.",
    "Keep TVBro open on this TV while recording. Closing the app or letting the TV sleep can stop an active recording.": "Podczas nagrywania pozostaw TVBro otwarte na tym telewizorze. Zamknięcie aplikacji lub uśpienie telewizora może przerwać nagrywanie.",
    "Loading recordings…": "Wczytywanie nagrań…",
    "Could not load recordings.": "Nie udało się wczytać nagrań.",
    "No recordings or schedules.": "Brak nagrań i zaplanowanych programów.",
    "Storage used: {used} / {limit}": "Zajęte miejsce: {used} / {limit}",
    "Recording": "Nagrywanie",
    "Scheduled": "Zaplanowano",
    "Saved": "Zapisano",
    "Failed": "Niepowodzenie",
    "Interrupted": "Przerwano",
    "Missed": "Pominięto",
    "Conflict": "Konflikt",
    "Cancelled": "Anulowano",
    "Stop": "Zatrzymaj",
    "Remove": "Usuń",
    "Cancel schedule": "Anuluj plan",
    "Recording started.": "Rozpoczęto nagrywanie.",
    "Recording scheduled.": "Zaplanowano nagranie.",
    "Weekly recording scheduled.": "Zaplanowano cotygodniowe nagrywanie.",
    "Weekly": "Co tydzień",
    "Recording stopped.": "Zatrzymano nagrywanie.",
    "Recording removed.": "Usunięto nagranie.",
    "Schedule cancelled.": "Anulowano plan nagrywania.",
    "Could not start recording.": "Nie udało się rozpocząć nagrywania.",
    "Could not schedule recording.": "Nie udało się zaplanować nagrania.",
    "Could not stop recording.": "Nie udało się zatrzymać nagrywania.",
    "Could not remove recording.": "Nie udało się usunąć nagrania.",
    "Could not cancel the schedule.": "Nie udało się anulować planu.",
    "Delete recording?": "Usunąć nagranie?",
    "Delete recording": "Usuń nagranie",
    "Cancel": "Anuluj",
    "Could not start playback.": "Nie udało się uruchomić odtwarzania.",
    "Could not stop playback.": "Nie udało się zatrzymać odtwarzania.",
    "Playback failed.": "Błąd odtwarzania.",
    "Paused": "Odtwarzanie wstrzymane",
    "Your library": "TWOJA BIBLIOTEKA",
    "On demand": "NA ŻĄDANIE",
    "All": "Wszystkie",
    "♡ Favorites": "♡ Ulubione",
    "♥ Favorites": "♥ Ulubione",
    "Lock / unlock item": "Zablokuj / odblokuj pozycję",
    "Previous": "Poprzednie",
    "Continue watching?": "Kontynuować oglądanie?",
    "This playlist is too large for this TV. Ask your provider for a smaller playlist and update the source link.": "Ta lista odtwarzania jest za duża dla tego telewizora. Poproś dostawcę o mniejszą listę i zaktualizuj jej adres w ustawieniach źródła.",
    "This TV is out of space for the playlist. Free up storage and try again.": "Na telewizorze brakuje miejsca na zapisanie listy odtwarzania. Zwolnij miejsce i spróbuj ponownie.",
    "Added to favorites.": "Dodano do ulubionych.",
    "Removed from favorites.": "Usunięto z ulubionych.",
    "Could not update favorites.": "Nie udało się zmienić ulubionych.",
    "Loading guide…": "Wczytywanie programu…",
    "♡ Favorite channel": "♡ Ulubiony kanał",
    "Protection updated.": "Zmieniono blokadę.",
    "Could not update protection.": "Nie udało się zmienić blokady.",
    "Protection is enabled. Enter the current PIN to make changes.": "Ochrona jest włączona. Zmiany wymagają obecnego PIN-u.",
    "Set a four-digit PIN to protect selected channels and categories.": "Ustaw czterocyfrowy PIN, aby chronić wybrane kanały i kategorie.",
    "New PIN": "Nowy PIN",
    "Yes": "Tak",
    "No": "Nie",
    "Save PIN and settings protection": "Zapisz PIN i ochronę ustawień",
    "Could not save parental controls.": "Nie udało się zapisać ochrony.",
    "Disable parental controls": "Wyłącz ochronę",
    "Could not disable parental controls.": "Nie udało się wyłączyć ochrony.",
    "Loading settings…": "Wczytywanie ustawień…",
    "Default": "Domyślnie",
    "Aspect ratio": "Proporcje obrazu",
    "Subtitles off": "Wyłącz napisy",
    "Could not select the profile.": "Nie można wybrać profilu.",
    "Connecting to cloud sync…": "Łączenie z panelem…",
    "Your profile, playlists and settings are downloaded. Continue to open your library.": "Profil, listy i ustawienia zostały pobrane. Wybierz Kontynuuj, aby otworzyć bibliotekę.",
    "Enter this code in the TVBro panel, then check the connection.": "Wpisz ten kod w panelu TVBro, a potem wybierz Sprawdź połączenie.",
    "New pairing code": "Nowy kod parowania",
    "Generate pairing code": "Generuj kod parowania",
    "This profile has no usable playlists.": "Profil nie zawiera źródła gotowego do oglądania.",
    "Unpair this device?": "Odłączyć panel?",
    "Downloaded sources and favorites will stay on this TV.": "Pobrane źródła i ulubione pozostaną na telewizorze.",
    "Saving source…": "Zapisywanie źródła…",
    "Could not save the source.": "Nie udało się zapisać źródła.",
    "Could not start the app.": "Nie udało się uruchomić aplikacji.",
    "Starting TVBro…": "Uruchamianie TVBro…",
    "Could not read TVBro data.": "Nie można odczytać danych TVBro.",
    "Restart TVBro and try again.": "Uruchom TVBro ponownie i spróbuj jeszcze raz.",
    "Who is watching?": "Kto ogląda?",
    "Continue without a profile": "Kontynuuj bez profilu",
    "Add IPTV source": "Dodaj źródło IPTV",
    "M3U playlist, Xtream Codes or an available Stalker portal.": "Lista M3U, Xtream Codes lub dostępny portal Stalker.",
    "Sample channels, movies and series.": "Przykładowe kanały, filmy i seriale.",
    "Back to profiles": "Wróć do profili",
    "Your TV": "TWOJA TELEWIZJA",
    "Add your source": "Dodaj swoje źródło",
    "Choose a saved source or enter your provider details.": "Wybierz zapisane źródło albo dodaj dane od swojego dostawcy.",
    "Your sources": "Twoje źródła",
    "· optional": "· opcjonalnie",
    "My TV": "Moja telewizja",
    "OK — edit field · Back — finish editing": "OK — edycja pola · Wstecz — zakończ edycję",
    "Cancel editing": "Anuluj edycję",
    "Library": "Biblioteka",
    "Channel name or number": "Nazwa lub numer kanału",
    "Clear search": "Wyczyść wyszukiwanie",
    "Lock / unlock category": "Blokada kategorii",
    "Select a channel to preview.": "Wybierz kanał, aby włączyć podgląd.",
    "Preview": "Podgląd",
    "Fullscreen": "Pełny ekran",
    "Lock / unlock channel": "Blokada kanału",
    "Search catalogue": "Szukaj w katalogu",
    "No items match": "Brak pozycji dla tego wyszukiwania.",
    "← Earlier": "← Wcześniej",
    "Later →": "Później →",
    "Previous channels": "Poprzednie kanały",
    "Next channels": "Następne kanały",
    "No programmes in this time range.": "Brak programu w wybranym przedziale.",
    "Check connection": "Sprawdź połączenie",
    "Choose a profile": "Wybierz profil panelu",
    "Arrows — choose": "Strzałki — wybór",
    "OK — open": "OK — otwórz",
    "Back — return": "Wstecz — powrót",
    "Player": "Odtwarzacz",
    "Playback position": "Pozycja odtwarzania",
    "Back to channels": "Wróć do kanałów",
    "Stop": "Zatrzymaj",
    "Hide controls": "Ukryj kontrolki",
    "OK — controls · Back — hide controls · Hold seek — keep seeking": "OK — kontrolki · Wstecz — ukryj kontrolki · Przytrzymaj przewijanie — przewijaj dalej",
    "← / → — adjust · OK — seek · Back — cancel": "← / → — wybierz pozycję · OK — przewiń · Wstecz — anuluj",
    "Previous channel": "Poprzedni kanał",
    "Channels": "Kanały",
    "No channel {number}": "Brak kanału {number}",
    "OK — controls · ↑ / ↓ — browse channels · ← / → — channel list · 0–9 — channel number": "OK — kontrolki · ↑ / ↓ — przeglądaj kanały · ← / → — lista kanałów · 0–9 — numer kanału",
    "OK — controls · Up / down with controls hidden — change channel": "OK — kontrolki · Góra / dół przy ukrytych kontrolkach — zmień kanał",
    "Enter your parental PIN.": "Podaj PIN kontroli rodzicielskiej.",
    "Incorrect PIN.": "Nieprawidłowy PIN.",
    "Language": "Język",
    "Source name": "Nazwa źródła",
    "Set up {profile}": "Skonfiguruj profil: {profile}",
    "{count} channels": "{count} kanałów",
    "Page {page}": "Strona {page}",
    "Protect settings: {value}": "Chroń ustawienia: {value}",
    "Source settings": "Ustawienia źródła",
    "Organize channels": "Uporządkuj kanały",
    "Channel name": "Nazwa kanału",
    "Empty restores the provider name": "Puste pole przywraca nazwę dostawcy",
    "Hidden": "Ukryty",
    "Hide channel": "Ukryj kanał",
    "Show channel": "Pokaż kanał",
    "Move up": "Przesuń w górę",
    "Move down": "Przesuń w dół",
    "Groups": "Grupy",
    "New group": "Nowa grupa",
    "Group name": "Nazwa grupy",
    "Delete group?": "Usunąć grupę?",
    "Channels stay in your source.": "Kanały pozostaną w źródle.",
    "Hide categories": "Ukryj kategorie",
    "EPG mapping": "Dopasowanie EPG",
    "Current programme in cache": "Bieżący program w pamięci podręcznej",
    "Programmes saved for other times": "Zapisane programy na inne godziny",
    "No cached programmes": "Brak zapisanych programów",
    "Cached EPG coverage unavailable": "Pokrycie zapisanej ramówki jest niedostępne",
    "Last EPG refresh failed.": "Ostatnie odświeżenie EPG nie powiodło się.",
    "{covered} of {total} channels have a current programme": "{covered} z {total} kanałów ma bieżącą ramówkę",
    "Latest cached programme ends {date}": "Ostatni zapisany program kończy się {date}",
    "Current programmes found on {covered} checked channels": "Znaleziono bieżący program na {covered} sprawdzonych kanałach",
    "Only channels without a current programme": "Tylko kanały bez bieżącej ramówki",
    "Apply correction to other channels": "Zastosuj korektę do innych kanałów",
    "This channel and the channels you select will use this guide channel and time correction.": "Ten kanał i wybrane kanały otrzymają to przypisanie EPG i tę korektę czasu.",
    "Save for {count} channels": "Zapisz dla {count} kanałów",
    "Find a guide channel by name or ID": "Szukaj kanału EPG według nazwy lub ID",
    "Automatic matching": "Automatyczne dopasowanie",
    "Selected guide channel: {id}": "Wybrany kanał EPG: {id}",
    "Time correction in minutes": "Korekta czasu w minutach",
    "Positive values move programmes later; negative values move them earlier.": "Wartości dodatnie przesuwają program później, ujemne wcześniej.",
    "Enter whole minutes between −1440 and 1440.": "Podaj całkowitą liczbę minut od −1440 do 1440.",
    "No XMLTV channel catalogue is cached yet. Refresh the guide first.": "Katalog kanałów XMLTV nie jest jeszcze zapisany. Najpierw odśwież program TV.",
    "Search programmes": "Szukaj audycji",
    "Searches the guide already loaded on this TV.": "Przeszukuje program TV wczytany na tym telewizorze.",
    "Extra EPG URLs": "Dodatkowe adresy EPG",
    "Add guide": "Dodaj program TV",
    "Clear a URL to remove that guide. Guides are tried in this order.": "Wyczyść adres, aby usunąć program TV. Kolejność określa priorytet.",
    "Playlist expiry": "Ważność źródła",
    "Expiry date unavailable": "Data ważności niedostępna",
    "Unlimited": "Bez ograniczeń",
    "Your playlist has expired.": "Ważność źródła wygasła.",
    "Your playlist expires on {date}.": "Ważność źródła wygasa {date}.",
    "Show protected content": "Pokaż chronione treści",
    "Hide protected content": "Ukryj chronione treści",
    "Automatic cloud sync": "Automatyczna synchronizacja z chmurą",
    "Primary EPG URL": "Główny adres EPG",
    "Catch-up timezone": "Strefa czasowa archiwum",
    "Catch-up offset (minutes)": "Przesunięcie archiwum (min)",
    "Catch-up day limit": "Limit dni archiwum",
    "Expiry reminder": "Przypomnienie o wygaśnięciu",
    "Playback buffer": "Bufor odtwarzania",
    "Stream format": "Format strumienia",
    "Maximum simultaneous streams": "Limit równoległych strumieni",
    "Stable": "Stabilny",
    "{days} days before": "{days} dni wcześniej",
    "Export encrypted backup": "Eksportuj szyfrowaną kopię",
    "Import encrypted backup": "Importuj szyfrowaną kopię",
    "Choose backup folder": "Wybierz folder kopii",
    "Choose backup file": "Wybierz plik kopii",
    "Use this folder": "Wybierz ten folder",
    "Up": "W górę",
    "File name": "Nazwa pliku",
    "Backup password": "Hasło kopii",
    "Confirm password": "Potwierdź hasło",
    "Use a password with at least 8 characters.": "Użyj hasła o długości co najmniej 8 znaków.",
    "Passwords do not match.": "Hasła nie są takie same.",
    "Encrypting backup…": "Szyfrowanie kopii…",
    "Reading encrypted backup…": "Odczytywanie szyfrowanej kopii…",
    "Backup saved: {path}": "Zapisano kopię: {path}",
    "Only the first 200 entries are shown. Open a folder to narrow the list.": "Wyświetlono pierwsze 200 pozycji. Otwórz folder, aby zawęzić listę.",
    "The backup adds recovery profiles. Your current profiles and settings stay as they are.": "Kopia zostanie dodana jako profile odzyskiwania. Obecne profile i ustawienia pozostaną bez zmian.",
    "{profiles} profiles · {sources} sources · {favorites} favorites": "{profiles} profili · {sources} źródeł · {favorites} ulubionych",
    "Add recovery profiles": "Dodaj profile odzyskiwania",
    "Recovery profiles added.": "Dodano profile odzyskiwania.",
    "EPG URL (optional)": "Adres EPG (opcjonalnie)"
  };
  var uiLabelAliases = {
    "Wybór profilu przy starcie": "Profile picker at startup",
    "Dopasuj": "Fit",
    "Pełny ekran": "Fill",
    "Automatycznie": "Automatic",
    "Automatyczna synchronizacja": "Automatic cloud sync",
    "Wyłączona": "Off",
    "Włączona": "On",
    "Główny adres EPG": "Primary EPG URL",
    "Dodatkowe adresy EPG": "Extra EPG URLs",
    "Strefa czasowa archiwum": "Catch-up timezone",
    "Przesunięcie archiwum (min)": "Catch-up offset (minutes)",
    "Limit dni archiwum": "Catch-up day limit",
    "Przypomnienie o wygaśnięciu": "Expiry reminder",
    "Bufor odtwarzania": "Playback buffer",
    "Format strumienia": "Stream format",
    "Limit równoległych strumieni": "Maximum simultaneous streams",
    "default": "Default",
    "stable": "Stable",
    "Podaj PIN profilu.": "Enter the PIN for this profile."
  };
  Object.keys(canonicalMessages).forEach(function (key) { trustedUiKeys[canonicalMessages[key]] = key; });
  Object.keys(uiMessages).forEach(function (key) { if (!trustedUiKeys[uiMessages[key]]) trustedUiKeys[uiMessages[key]] = key; });
  var pageSize = 80;
  var livePageSize = 40;
  var homeHistoryPageSize = 12;
  var guideRowHeight = 52, guideWindowSize = 40;
  var view = {
    screen: 'sources', kind: 'm3u', busy: false, profiles: [], profile: null,
    sources: [], settings: {}, caps: {}, history: [], favorites: [], source: null,
    categories: [], channels: [], filtered: [], category: null, page: 0, liveFocusIndex: 0, historyPage: 0,
    recordings: [], schedules: [], recordingQuota: null, recordingRequest: 0, recordingActive: false,
    player: false, playerReady: false, preview: false, chrome: true, channel: null, item: null,
    sourceId: null, playingState: {}, request: 0, playbackRequest: 0,
    mediaRequest: 0, guideRequest: 0, nowNextRequest: 0, statusStage: null, mediaKind: 'movie', mediaCategory: null,
    mediaPage: 1, mediaCategories: [], nowNext: {}, guideStartIndex: 0, guideFrom: 0, guideVisible: true, guideFilter: null,
    guideData: Object.create(null), guideDataOrder: [], guideDataRange: '',
    manageProfiles: false, profileSelecting: false, editSource: null, episodes: null, sourceSetup: false,
    pairingOnboarding: false, pairingReturn: 'settings', pairingReady: false,
    pairingPaired: false, pairingBusy: false, pairingDownloading: false, pairingRequest: 0,
    pairingExpiresAt: 0, pairingRetryAt: 0, pairingQrLink: '', pairingQrData: '', pairingStage: '',
    languageSelected: false, languageCode: 'en', languages: [], languageReturn: false,
    languagePrevious: 'en', languageSaving: false, trialRequest: 0, trialShown: false
  };
  var fieldInputs = {}, dialogs = [], hideTimer = null, searchTimer = null, editableSequence = 0;
  var mediaSearchTimer = null, returnFocus = null, pairingTimer = null;
  var previewIdleTimer = null;
  var exitPending = null;
  var playerZapTimer = null, playerZapFeedbackTimer = null, playerZapPending = null, playerZapDigits = '', previousPlayer = null, readyPlayer = null;
  var guideScrollTimer = null, guideClockTimer = null, guidePaintScheduled = false, guideRenderState = null, channelNowNextTimer = null;
  var previewStart = null, playerStart = null, playerContent = null, nowNextStart = null, mediaStart = null, detailsStart = null;
  var seekIntent = null, seekTimer = null, seekFlight = null, seekHold = null, seekFeedbackTimer = null, scrub = null;
  var timeshiftRange = null, timeshiftRequest = 0, timeshiftFlight = null, timeshiftAt = 0;
  var episodeNavigation = null, completedEpisodeRequest = null;
  var childrenStart = null, guideStart = null;
  var suspendedDetails = null;
  var seriesList = null, seriesScrollScheduled = false;
  var mediaMetadataRequest = null, mediaMetadataSource = null, mediaMetadataProfile = null;
  var mediaMetadata = Object.create(null), mediaMetadataOrder = [], mediaEnrichmentQueue = [], mediaEnrichmentActive = false, mediaEnrichmentBlocked = false;
  var artworkScheduled = false;
  var artworkFlights = Object.create(null), artworkInFlight = 0;
  var artworkHosts = Object.create(null), artworkFailures = Object.create(null);
  function byId(id) { return document.getElementById(id); }
  function t(key, parameters) {
    var values = Object.assign({ app: 'TVBro' }, parameters || {});
    var translated = core.translateUi(key, uiLanguage, JSON.stringify(values));
    if (uiLanguage === 'pl' && !Object.prototype.hasOwnProperty.call(canonicalMessages, key) && Object.prototype.hasOwnProperty.call(uiMessages, key)) {
      translated = uiMessages[key].replace(/\{(\w+)\}/g, function (match, name) { return values[name] == null ? match : String(values[name]); });
    }
    return translated;
  }
  // These inputs are authored platform field labels or errors, never catalogue/user data.
  function uiLabel(value) {
    var label = String(value == null ? '' : value);
    return t((Object.prototype.hasOwnProperty.call(uiLabelAliases, label) ? uiLabelAliases[label] : null) || trustedUiKeys[label] || label);
  }
  function captureStaticUi(node) {
    if (node.nodeType === 3) {
      var key = node.nodeValue.trim();
      if (key) staticUi.push({ node: node, key: key, before: node.nodeValue.slice(0, node.nodeValue.indexOf(key)), after: node.nodeValue.slice(node.nodeValue.indexOf(key) + key.length) });
      return;
    }
    if (node.nodeType !== 1 || /^(SCRIPT|STYLE|OBJECT)$/.test(node.tagName)) return;
    ['placeholder', 'aria-label', 'alt', 'title'].forEach(function (attribute) {
      var value = node.getAttribute(attribute); if (value) staticUi.push({ node: node, key: value, attribute: attribute });
    });
    for (var child = node.firstChild; child; child = child.nextSibling) captureStaticUi(child);
  }
  function applyUiLanguage(code) {
    uiLanguage = code; document.documentElement.lang = code;
    document.documentElement.dir = code === 'ar' ? 'rtl' : 'ltr';
    staticUi.forEach(function (entry) {
      if (entry.attribute) entry.node.setAttribute(entry.attribute, t(entry.key));
      else entry.node.nodeValue = entry.before + t(entry.key) + entry.after;
    });
  }
  function routeAfterLanguage() {
    if (!view.profile && !view.profiles.length) { showProfileLocation(); return; }
    if (view.profile && view.profile.locked && view.settings.profilePickerStartup !== 'always') {
      showProfiles(); selectExistingProfile(view.profile); return;
    }
    if (!view.profile || view.showProfilePicker) showProfiles();
    else { openProfileContent(); refreshParental().catch(report); }
  }
  function openProfileContent() {
    var active = view.sources.filter(function (source) { return source.id === view.activeSourceId; })[0];
    if (active) {
      cancelSourceEdit(); clear(byId('home-history-list')); byId('home-history').hidden = true;
      text(byId('home-source'), sourceName(active)); showScreen('home'); return loadSource(active);
    }
    if (view.sources.length) showSources(); else showSetup();
  }
  function showLanguage(fromSettings) {
    view.languageReturn = fromSettings === true; view.languagePrevious = view.languageCode;
    showScreen('language', false); renderLanguages();
  }
  function deviceLanguage(languages) {
    var browser = typeof navigator === 'undefined' ? {} : navigator;
    var preferences = (browser.languages || []).concat(browser.language || []);
    for (var i = 0; i < preferences.length; i++) {
      var base = preferences[i].toLowerCase().split(/[-_]/)[0];
      if (base === 'in') base = 'id';
      var match = languages.filter(function (language) { return language.code.split('-')[0] === base; })[0];
      if (match) return match.code;
    }
    return null;
  }
  function renderLanguages(focusContinue) {
    var parent = byId('language-list'), previousScroll = parent.scrollTop; clear(parent);
    var languages = view.languages.length ? view.languages : JSON.parse(core.appLanguages());
    var suggested = view.deviceLanguage;
    if (suggested) languages = languages.filter(function (language) { return language.code === suggested; })
      .concat(languages.filter(function (language) { return language.code !== suggested; }));
    languages.forEach(function (language) {
      var selected = language.code === uiLanguage;
      var node = button(null, 'button language-choice', function () {
        if (!view.languageReturn) { saveLanguage(language.code); return; }
        applyUiLanguage(language.code); renderLanguages(true); text(byId('language-error'), '');
      });
      var name = element('span', 'language-choice-name', language.name);
      name.setAttribute('lang', language.code); name.setAttribute('dir', 'auto');
      node.appendChild(name);
      if (language.code === suggested) {
        var hint = element('span', 'language-device', t('Device language'));
        hint.setAttribute('aria-hidden', 'true'); node.appendChild(hint);
      }
      node.setAttribute('aria-pressed', selected ? 'true' : 'false'); node.disabled = view.languageSaving; parent.appendChild(node);
    });
    byId('language-continue').hidden = !view.languageReturn && languages.length > 0;
    byId('language-continue').disabled = view.languageSaving; byId('language-back').hidden = !view.languageReturn;
    byId('language-back').disabled = view.languageSaving;
    parent.scrollTop = previousScroll;
    focus(focusContinue ? byId('language-continue') : parent.querySelector('[aria-pressed="true"]') || parent.firstChild || byId('language-continue'));
  }
  function saveLanguage(code) {
    if (view.languageSaving) return;
    view.languageSaving = true; applyUiLanguage(code); renderLanguages(); text(byId('language-error'), '');
    query('language.set', { code: code }).then(function (data) {
      if (!data || data.languageSelected !== true || data.languageCode !== code) throw new Error('Language was not saved.');
      view.languageSaving = false; view.languageCode = data.languageCode; view.languageSelected = data.languageSelected === true;
      view.languages = array(data.languages); applyUiLanguage(view.languageCode);
      if (view.languageReturn) showSettings('language'); else routeAfterLanguage();
    }).catch(function () {
      view.languageSaving = false; renderLanguages(); text(byId('language-error'), t('Could not save the language. Please try again.'));
    });
  }
  function leaveLanguage() {
    if (view.languageSaving) return;
    if (view.languageReturn) { applyUiLanguage(view.languagePrevious); showSettings('language'); }
    else requestExit();
  }
  function text(node, value) { node.textContent = value == null ? '' : String(value); }
  function clear(node) { while (node.firstChild) node.removeChild(node.firstChild); }
  function array(value) { return Array.isArray(value) ? value : value && Array.isArray(value.items) ? value.items : []; }
  function message(error, fallback) {
    var value; try { value = error && error.message; } catch (_) {}
    if (typeof value !== 'string' || !value || value === 'Nie udało się wykonać operacji.' || value === 'Something went wrong.') {
      return bootFailureMessage(error, fallback || t('Could not perform this action.'));
    }
    return uiLabel(value);
  }
  function status(value, error, loading) {
    view.statusStage = null;
    var node = byId('app-status'), pending = !!value && !error && (loading === true || view.busy || view.pairingBusy);
    text(node, value); node.className = 'app-status' + (error ? ' is-error' : '') + (pending && view.screen !== 'pairing' ? ' is-busy' : '');
    node.setAttribute('aria-busy', pending ? 'true' : 'false');
    if (view.screen === 'settings') {
      var settingsStatus = byId('settings-status');
      text(settingsStatus, value);
      settingsStatus.className = error ? 'is-error' : '';
    }
    if (view.setupLoad) {
      view.setupLoad.message = value;
      view.setupLoad.error = !!error;
    }
    renderSetupProgress();
  }
  function renderSetupProgress(preparation) {
    var panel = byId('setup-progress'), load = view.setupLoad;
    panel.hidden = !load;
    byId('app-shell').setAttribute('data-setup-progress', load ? 'true' : 'false');
    var phases = {waiting:'Waiting for the source…',downloading:'Downloading data…',processing:'Processing data…',saving:'Saving the library…'};
    var phase = load && !load.error && Object.prototype.hasOwnProperty.call(phases, load.importProgress) ? t(phases[load.importProgress]) : '';
    var caption = byId('setup-progress-phase');
    if (caption.textContent !== phase) text(caption, phase);
    if (!load) return;
    if (preparation) load.sections = preparation.sections || {};
    var sections = load.sections || {};
    var labels = {ready:'Ready',empty:'No items',failed:'Unavailable',unavailable:'Unavailable',pending:'Waiting'};
    text(byId('setup-progress-title'), t(load.error ? 'Could not load the source.' : 'Preparing your library…'));
    var summary = byId('setup-progress-summary');
    if (summary.textContent !== load.message) text(summary, load.message);
    byId('setup-progress-stages').hidden = !!load.error;
    byId('setup-load-retry').hidden = !load.error;
    byId('setup-load-edit').hidden = !load.error || !!(load.config && load.config.kind === 'demo');
    var canRefresh = load.error && load.config && load.config.kind !== 'demo' && view.profile && view.profile.source === 'cloud' && cap('pairing');
    byId('setup-load-refresh').hidden = !canRefresh;
    byId('setup-refresh-hint').hidden = !canRefresh;
    byId('setup-load-edit').className = canRefresh ? 'button' : 'button button-primary';
    ['live','movie','series','epg'].forEach(function (kind) {
      var value = sections[kind] && sections[kind].status;
      var row = byId('setup-progress-' + kind);
      text(row, t(labels[value] || 'Waiting'));
      row.setAttribute('data-state', value || 'pending');
    });
  }
  function afterLoadingPaint() {
    return new Promise(function (resolve) {
      var done = false, fallback = window.setTimeout(finish, 100);
      function finish() { if (done) return; done = true; window.clearTimeout(fallback); resolve(); }
      try {
        if (!document.hidden && typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(function () { window.setTimeout(finish, 0); });
        else window.setTimeout(finish, 0);
      } catch (_) { window.setTimeout(finish, 0); }
    });
  }
  function visible(node) { return node && !node.disabled && node.offsetWidth > 0 && node.offsetHeight > 0; }
  function focus(node) {
    if (!visible(node)) return;
    node.focus();
    if (node.scrollIntoViewIfNeeded) node.scrollIntoViewIfNeeded(false); else node.scrollIntoView(false);
  }
  function element(tag, className, value) { var node = document.createElement(tag); if (className) node.className = className; if (value != null) text(node, value); return node; }
  function button(label, className, action) { var node = element('button', className, label); node.type = 'button'; node.setAttribute('data-nav', ''); node.addEventListener('click', action); return node; }
  function artworkUrl(url, className, item) {
    if (className !== 'media-poster' && className !== 'details-poster' && className !== 'details-backdrop' && className !== 'episode-image') return url;
    var sharper = className === 'episode-image' || className === 'details-backdrop' && item && item.kind !== 'movie';
    if (sharper && /^https:\/\/static\.tvmaze\.com\//i.test(url)) {
      var tvmaze = item && item.extra && item.extra.metadata && item.extra.metadata.tvmaze;
      var providerImage = tvmaze && tvmaze.image;
      if (providerImage && providerImage.medium === url && /^https:\/\/static\.tvmaze\.com\//i.test(providerImage.original)) return providerImage.original;
    }
    var match = /^((?:https?:)?\/\/image\.tmdb\.org\/t\/p\/)(original|w([0-9]+)(?:_and_h[0-9]+_bestv2)?)(\/[a-z0-9_-]+\.(?:jpe?g|png|webp))$/i.exec(url);
    var width = className === 'details-backdrop' || sharper ? 780 : 342;
    if (!match || match[2] !== 'original' && (sharper ? Number(match[3]) >= width : Number(match[3]) <= width)) return url;
    return match[1] + 'w' + width + match[4];
  }
  function image(url, className, parent, item, alternatives) {
    var thumbnail = artworkUrl(url, className, item), fallbacks = thumbnail !== url ? [url] : [];
    if (alternatives) fallbacks = fallbacks.concat(alternatives);
    var node = element('img', className); node.alt = ''; node.hasArtworkFallback = fallbacks.length > 0;
    node.addEventListener('error', function () {
      var fallback = fallbacks.shift();
      this.hasArtworkFallback = fallbacks.length > 0;
      if (fallback) { this.setAttribute('data-artwork-src', fallback); scheduleArtwork(); }
      else this.hidden = true;
    });
    node.setAttribute('data-artwork-src', thumbnail); parent.appendChild(node); scheduleArtwork(); return node;
  }
  function startArtwork(node, url) {
    var now = Date.now(), address = document.createElement('a'); address.href = url;
    var host = address.host || 'local', state = artworkHosts[host];
    if (!state) {
      // Bound session bookkeeping while retaining hosts that are cooling down.
      Object.keys(artworkHosts).forEach(function (key) {
        if (artworkHosts[key].next < now - 60000 && artworkHosts[key].until < now) delete artworkHosts[key];
      });
      if (Object.keys(artworkHosts).length >= 64) return;
      state = artworkHosts[host] = { next: 0, until: 0, failures: 0 };
    }
    if (state.until > now || artworkFailures[url] > now) {
      if (node.hasArtworkFallback) {
        node.removeAttribute('data-artwork-src');
        node.dispatchEvent(new Event('error'));
      }
      return;
    }
    if (artworkInFlight >= 2 || artworkFlights[url]) return;
    state.next = now; artworkFlights[url] = true; artworkInFlight++;
    var done = false, timeout;
    function finish(failed) {
      if (done) return; done = true; clearTimeout(timeout);
      node.removeEventListener('load', loaded); node.removeEventListener('error', failedLoad);
      delete artworkFlights[url]; artworkInFlight--;
      if (failed) {
        var keys = Object.keys(artworkFailures);
        if (keys.length >= 256) delete artworkFailures[keys[0]];
        artworkFailures[url] = Date.now() + 60000;
        // <img> does not expose HTTP status on Tizen. Three consecutive
        // failures pause this artwork host, without blocking playback/API.
        if (++state.failures >= 3) state.until = Date.now() + 60000;
      } else state.failures = 0;
      scheduleArtwork();
    }
    function loaded() { finish(false); }
    function failedLoad() { finish(true); }
    node.addEventListener('load', loaded); node.addEventListener('error', failedLoad);
    timeout = setTimeout(function () {
      finish(true); node.removeAttribute('src'); node.dispatchEvent(new Event('error'));
    }, 15000);
    node.removeAttribute('data-artwork-src'); node.src = url;
  }
  function scheduleArtwork() {
    if (artworkScheduled) return;
    artworkScheduled = true;
    afterLoadingPaint().then(function () {
      artworkScheduled = false; if (document.hidden || view.player && !dialogs.length || artworkInFlight >= 2) return;
      var scope = dialogs.length ? dialogs[dialogs.length - 1].node : document;
      var nodes = scope.querySelectorAll('img[data-artwork-src]'), margin = Math.min(160, window.innerHeight / 6);
      for (var i = 0; i < nodes.length && artworkInFlight < 2; i++) {
        var node = nodes[i]; if (!visible(node)) continue;
        var rect = node.getBoundingClientRect(), top = 0, left = 0, right = window.innerWidth, bottom = window.innerHeight;
        for (var clip = node.parentNode; clip && clip !== document.body; clip = clip.parentNode) {
          if (clip.scrollHeight > clip.clientHeight || clip.scrollWidth > clip.clientWidth) {
            var bounds = clip.getBoundingClientRect(); top = Math.max(top, bounds.top); left = Math.max(left, bounds.left);
            right = Math.min(right, bounds.right); bottom = Math.min(bottom, bounds.bottom);
          }
        }
        if (bottom > top && right > left && rect.bottom >= top - margin && rect.top <= bottom + margin && rect.right >= left - margin && rect.left <= right + margin) {
          startArtwork(node, node.getAttribute('data-artwork-src'));
        }
      }
    });
  }
  function cap(name) { return view.caps[name] === true; }
  function busy(value) {
    var controls = document.querySelectorAll('#source-form input, #source-form button, .source-open, .source-edit, .source-remove, #home-view button');
    view.busy = value; for (var i = 0; i < controls.length; i++) controls[i].disabled = value;
    syncPreviewIdleTimer();
  }
  function cancelled() { var error = new Error(t("Cancelled.")); error.code = 'ui_cancelled'; return error; }
  function report(error, fallback) { if (!error || error.code !== 'ui_cancelled') status(message(error, fallback || t("Could not perform this action.")), true); }
  function bootFailureMessage(error, context) {
    var allowed = ['Error', 'UnknownError', 'NotSupportedError', 'TypeError', 'SyntaxError', 'SecurityError', 'TypeMismatchError', 'QuotaExceededError', 'InvalidStateError', 'VerificationError', 'InvalidValuesError', 'NotFoundError', 'CloudError', 'NetworkError', 'ProtocolError', 'SessionError', 'TimeoutError', 'AbortError', 'ConfigurationError', 'CloudStateError', 'CloudCapabilityError', 'CryptoError', 'CryptoUnsupportedError', 'CryptoLockedError', 'CryptoRollbackError'];
    var candidate, status, operation, code, origin, detail = '', name = 'Error';
    try { candidate = error && error.name; } catch (_) {}
    if (typeof candidate === 'string' && allowed.indexOf(candidate) >= 0) name = candidate;
    if (name === 'CloudError') { try { status = error.status; } catch (_) {} }
    var http = typeof status === 'number' && status % 1 === 0 && status >= 100 && status <= 599 ? ' / HTTP ' + status : '';
    try { operation = error && error.cloudOperation; code = error && error.code; } catch (_) {}
    if (operation === 'signup' || operation === 'request_pairing') detail += ' / ' + operation;
    if (code === 'origin_not_allowed') detail += ' / Origin rejected';
    else if (code === '42501') detail += ' / Access denied';
    if (name === 'CloudError' && status === 403) {
      try { origin = window.location.origin; } catch (_) {}
      if (typeof origin === 'string' && origin.length <= 128 && !/\s/.test(origin) &&
          (origin === 'null' || origin === 'file://' || /^[a-z][a-z0-9+.-]*:\/\/[a-z0-9.-]+(?::[0-9]{1,5})?$/i.test(origin))) detail += ' / origin: ' + origin;
    }
    return (context || t('Could not read TVBro data.')) + ' (' + name + http + detail + ')' + (context ? '' : ' ' + t('Restart TVBro and try again.'));
  }
  function query(action, args, prompted) {
    return Promise.resolve().then(function () { return platform.query(action, args || {}); }).catch(function (error) {
      if (!prompted && error && (error.code === 'pin_required' || error.code === 'pin_invalid')) {
        return pinPrompt(error.message).then(function (pin) {
          var next = Object.assign({}, args || {});
          next[action === 'profiles.pin' || action === 'profiles.rename' || action === 'profiles.delete' ? 'currentPin' : 'pin'] = pin;
          return query(action, next, true);
        });
      }
      throw error;
    });
  }
  function dialog(title, wide, onCancel) {
    stopSeekHold();
    cancelPlayerZap();
    var layer = byId('modal-layer'), previous = dialogs[dialogs.length - 1];
    if (previous) {
      previous.node.hidden = true;
      if (previous.resetPremiumCarousel) previous.resetPremiumCarousel();
    }
    var styled = view.player || ['home', 'language', 'profile-location', 'profiles', 'setup', 'sources', 'settings', 'pairing'].indexOf(view.screen) >= 0;
    var settings = view.screen === 'settings';
    var node = element('section', 'dialog' + (wide ? ' dialog-wide' : '') + (styled ? ' app-dialog' : '') + (settings ? ' settings-dialog' : ''));
    if (settings) {
      layer.classList.add('settings-modal');
      byId('settings-view').setAttribute('aria-hidden', 'true');
    }
    node.setAttribute('role', 'dialog'); node.setAttribute('aria-modal', 'true'); node.setAttribute('aria-label', title);
    var heading = element('h2', '', title), body = element('div', 'dialog-body'), error = element('p', 'dialog-error'), actions = element('div', 'dialog-actions');
    if (settings) error.setAttribute('role', 'status');
    node.appendChild(heading); node.appendChild(body); node.appendChild(error); node.appendChild(actions); layer.appendChild(node); layer.hidden = false;
    var record = { node: node, body: body, error: error, actions: actions, focus: document.activeElement, onCancel: onCancel };
    dialogs.push(record); document.body.classList.add('dialog-open'); window.clearTimeout(hideTimer); hideTimer = null; syncPreviewIdleTimer(); return record;
  }
  function closeDialog(cancel, expected) {
    if (!dialogs.length || expected && dialogs[dialogs.length - 1] !== expected) return;
    var record = dialogs.pop(), inputs = record.node.querySelectorAll('input'); record.closed = true;
    if (record.disposePremiumCarousel) record.disposePremiumCarousel();
    if (record.homePremium && !dialogs.some(function (open) { return open.homePremium; })) document.body.classList.remove('home-premium-open');
    for (var i = 0; i < inputs.length; i++) inputs[i].value = '';
    record.node.parentNode.removeChild(record.node);
    var previous = dialogs[dialogs.length - 1];
    if (previous) {
      previous.node.hidden = false;
      if (previous.resetPremiumCarousel) previous.resetPremiumCarousel();
    } else {
      var layer = byId('modal-layer'); layer.hidden = true; layer.classList.remove('settings-modal'); document.body.classList.remove('dialog-open');
      if (view.screen === 'settings') byId('settings-view').setAttribute('aria-hidden', 'false');
    }
    if (record.playerChannels) document.body.classList.remove('player-channel-panel');
    var settingKey = view.screen === 'settings' && record.focus && record.focus.getAttribute && record.focus.getAttribute('data-setting-key');
    if (settingKey && !dialogs.length && !visible(record.focus)) focusSetting(settingKey); else focus(record.focus);
    if (!visible(document.activeElement) || document.activeElement === document.body) {
      var root = dialogs.length ? dialogs[dialogs.length - 1].node : view.player ? byId('player-chrome') : byId(view.screen + '-view');
      var candidates = root.querySelectorAll('[data-nav]');
      for (var j = 0; j < candidates.length; j++) if (visible(candidates[j])) { focus(candidates[j]); break; }
    }
    if (cancel && record.onCancel) record.onCancel();
    if (!dialogs.length && view.player && !record.followsPlayback) showChrome(true);
    resetPreviewIdleTimer();
    if (view.screen === 'media' && !dialogs.length) pumpMediaEnrichment();
  }
  function closeAllDialogs() { while (dialogs.length) closeDialog(true); }
  function dialogButton(record, label, action, primary) { var node = button(label, 'button' + (primary ? ' button-primary' : ''), action); record.actions.appendChild(node); return node; }
  function editableInput(parent, label, type, value, maxLength) {
    var node = element('input'), id = 'dialog-input-' + (++editableSequence);
    var caption = element('label', '', label); caption.htmlFor = id;
    node.id = id; node.type = type || 'text'; node.value = value || ''; node.readOnly = true; node.autocomplete = 'off';
    node.setAttribute('data-nav', ''); node.setAttribute('data-editable', ''); node.setAttribute('autocapitalize', 'off'); node.setAttribute('spellcheck', 'false');
    if (maxLength) node.maxLength = maxLength;
    parent.appendChild(caption); parent.appendChild(node); return node;
  }
  // Editors reuse the loaded catalogue and mount only one small page of rows.
  function pagedEditor(title, rows, label, action, searchLabel, pressed) {
    var record = dialog(title, true), page = 0, timer = null;
    var input = editableInput(record.body, searchLabel || t('Search channels'), 'search', '', 200);
    var list = element('div', 'dialog-list'), count = element('p', 'muted editor-count'); record.body.appendChild(list); record.body.appendChild(count);
    record.rows = rows;
    record.repaint = function (keepPage) {
      if (record.closed) return;
      if (!keepPage) page = 0;
      var term = input.value.toLowerCase(), filtered = record.rows.filter(function (row) { return !term || label(row).toLowerCase().indexOf(term) >= 0; });
      var pages = Math.max(1, Math.ceil(filtered.length / 40)); page = Math.max(0, Math.min(page, pages - 1)); clear(list);
      filtered.slice(page * 40, (page + 1) * 40).forEach(function (row) {
        var choice = button(label(row), 'button editor-item', function () {
          action(row, record);
          if (pressed) mark();
        });
        function mark() { var value = pressed(row); choice.setAttribute('aria-pressed', value ? 'true' : 'false'); choice.classList.toggle('selected-option', value); }
        if (pressed) mark();
        list.appendChild(choice);
      });
      previous.disabled = page === 0; next.disabled = page + 1 >= pages; text(count, (page + 1) + ' / ' + pages + ' · ' + filtered.length);
    };
    input.addEventListener('input', function () { window.clearTimeout(timer); timer = window.setTimeout(function () { timer = null; record.repaint(); }, 180); });
    var previous = dialogButton(record, t('Previous'), function () { page--; record.repaint(true); focus(list.firstChild || input); });
    var next = dialogButton(record, t('Next'), function () { page++; record.repaint(true); focus(list.firstChild || input); });
    dialogButton(record, t('Back'), function () { window.clearTimeout(timer); closeDialog(true, record); });
    record.repaint(); focus(input); return record;
  }
  function pinInput(parent, label) {
    var input = editableInput(parent, label, 'password', '', 4);
    input.setAttribute('inputmode', 'numeric');
    input.addEventListener('click', function () { if (input.readOnly) beginEditing(input); });
    return input;
  }
  function pinPrompt(description) {
    return new Promise(function (resolve, reject) {
      var record = dialog(t("Profile PIN"), false, function () { reject(cancelled()); });
      record.body.appendChild(element('p', 'muted', description || t("Enter the PIN for this profile.")));
      var input = pinInput(record.body, 'PIN');
      record.error.setAttribute('role', 'alert');
      function submit() {
        var pin = input.value;
        if (!/^[0-9]{4}$/.test(pin)) { text(record.error, t('Enter a 4-digit PIN.')); beginEditing(input); return; }
        closeDialog(false, record); resolve(pin);
      }
      input.addEventListener('keydown', function (event) {
        var key = event.keyCode || event.which;
        if (key !== 13 && key !== 65376 && key !== 27) return;
        event.preventDefault(); event.stopPropagation();
        if (event.repeat) return;
        if (key === 27) closeDialog(true, record); else submit();
      });
      dialogButton(record, t("Continue"), submit, true);
      dialogButton(record, t("Cancel"), function () { closeDialog(true, record); });
      beginEditing(input);
    });
  }
  function confirmAction(title, description, action, lockClose) {
    var record = dialog(title); record.body.appendChild(element('p', 'muted', description));
    dialogButton(record, t("Confirm"), function () {
      var controls = record.actions.querySelectorAll('button'); for (var i = 0; i < controls.length; i++) controls[i].disabled = true;
      record.lockClose = lockClose;
      Promise.resolve().then(action).then(function () { closeDialog(false, record); }, function (error) {
        record.lockClose = false;
        for (var j = 0; j < controls.length; j++) controls[j].disabled = false;
        if (lockClose) focus(cancel);
        text(record.error, lockClose && error && error.code === 'ui_cancelled' ? '' : message(error, t("Could not perform this action.")));
      });
    }, true);
    var cancel = dialogButton(record, t("Cancel"), function () { closeDialog(true); });
    focus(cancel);
  }
  function requestExit() {
    if (exitPending) return;
    function exit() {
      if (exitPending) return exitPending;
      exitPending = Promise.resolve().then(function () { return platform.exit(); });
      return exitPending.then(function () { exitPending = null; }, function (error) { exitPending = null; throw error; });
    }
    if (window.TVBroPlatformAdapters && window.TVBroPlatformAdapters.confirmExit === true) {
      confirmAction(t('Exit TVBro?'), t('Do you want to close TVBro?'), exit);
    } else exit().catch(report);
  }
  function optionDialog(title, options, selected, action) {
    var record = dialog(title), list = element('div', 'dialog-list'); record.body.appendChild(list);
    var selectedButton = null, settings = view.screen === 'settings';
    options.forEach(function (option) {
      var row = button(option.label, 'button' + (option.value === selected ? ' selected-option' : ''), function () {
        if (settings && record.saving) return;
        record.saving = true;
        Promise.resolve().then(function () { return action(option.value); }).then(function () { closeDialog(false, record); }, function (error) {
          record.saving = false; text(record.error, message(error, t("Could not change the setting.")));
        });
      });
      if (settings) row.setAttribute('aria-pressed', option.value === selected ? 'true' : 'false');
      if (option.value === selected) selectedButton = row;
      list.appendChild(row);
    });
    dialogButton(record, t("Back"), function () { closeDialog(true); }); focus(settings && selectedButton || list.querySelector('button') || record.actions.firstChild);
  }
  function showScreen(name, target) {
    if (view.screen === 'home' && name !== 'home') {
      while (dialogs.length && dialogs[dialogs.length - 1].homePremium) closeDialog(false);
    }
    if (suspendedDetails && name !== suspendedDetails.screen) discardDetails();
    cancelPlayerZap();
    cancelPreviewIdleTimer();
    if (view.screen === 'pairing' && name !== 'pairing') { stopPairingWatch(); ++view.pairingRequest; }
    if (name !== 'catalog') { window.clearTimeout(searchTimer); searchTimer = null; window.clearTimeout(guideScrollTimer); guideScrollTimer = null; window.clearTimeout(channelNowNextTimer); channelNowNextTimer = null; ++view.guideRequest; }
    if (name !== 'media') { window.clearTimeout(mediaSearchTimer); mediaSearchTimer = null; ++view.mediaRequest; resetMediaMetadata(null, null, null); }
    if (name !== view.screen) detailsStart = null;
    var screens = document.querySelectorAll('[data-screen]');
    for (var i = 0; i < screens.length; i++) screens[i].hidden = screens[i].getAttribute('data-screen') !== name;
    view.screen = name;
    view.setupLoad = null;
    var shell = byId('app-shell'), header = document.querySelector('.app-header');
    shell.setAttribute('data-active-screen', name);
    var settingsBackdrop = name === 'settings' && view.settingsOrigin && view.settingsOrigin.screen === 'home';
    shell.setAttribute('data-settings-home', settingsBackdrop ? 'true' : 'false');
    byId('home-view').setAttribute('aria-hidden', settingsBackdrop ? 'true' : 'false');
    header.setAttribute('aria-hidden', name === 'settings' ? 'true' : 'false');
    var section = name === 'catalog' || name === 'media';
    var toolbar = section && byId(name + '-view').querySelector('.catalog-toolbar, .guide-toolbar');
    if (toolbar) toolbar.insertBefore(header, toolbar.firstChild);
    else shell.insertBefore(header, shell.firstChild);
    var onboarding = name === 'language' || name === 'profile-location' || name === 'profiles' || name === 'setup' || name === 'pairing';
    byId('show-home').hidden = !view.source || name === 'home' || onboarding;
    byId('show-sources').hidden = section || !view.profile || name === 'sources' || onboarding;
    byId('show-profiles').hidden = section || !cap('profiles') || onboarding;
    byId('show-settings').hidden = section || !view.profile || name === 'settings' || onboarding;
    if (name !== 'catalog' && view.preview && !view.player) suspendPreview();
    status(''); if (target !== false) focus(target || byId(name + '-view').querySelector('[data-nav]')); scheduleArtwork();
  }
  function applyBootstrap(data) {
    view.profiles = array(data.profiles); view.profile = data.profile || null; view.sources = array(data.sources);
    view.settings = data.settings || {}; view.caps = data.capabilities || {}; view.favorites = []; view.history = array(data.history);
    view.activeSourceId = data.activeSourceId || null;
    view.showProfilePicker = data.showProfilePicker === true;
    view.languageSelected = data.languageSelected === true; view.languageCode = data.languageCode || 'en';
    view.languages = array(data.languages); applyUiLanguage(view.languageCode);
    ['movie', 'series', 'favorites'].forEach(function (kind) { byId('home-' + kind).hidden = !cap(kind === 'movie' ? 'movies' : kind); });
    byId('home-recordings').hidden = !cap('recording'); updateRecordingControls();
    ['m3u', 'xtream', 'stalker'].forEach(function (kind) { byId('kind-' + kind).hidden = (view.caps.sourceKinds || []).indexOf(kind) < 0; });
    if ((view.caps.sourceKinds || []).indexOf(view.kind) < 0) view.kind = (view.caps.sourceKinds || [])[0] || 'm3u';
    byId('show-guide').hidden = !cap('guide'); byId('preview-panel').hidden = !cap('preview'); renderFields(); renderSources();
  }
  function refreshBootstrap() { return query('bootstrap').then(function (data) { applyBootstrap(data); return data; }); }
  function refreshProfileListing() {
    if (!view.languageSelected || view.busy || view.profileSelecting || dialogs.length || view.screen === 'pairing') return Promise.resolve();
    var request = view.request;
    return query('profiles.list', {preserveSelection:true}).then(function (data) {
      if (request !== view.request) return;
      view.profiles = array(data.profiles);
      if (view.screen === 'profiles') renderProfiles();
    }).catch(function () {});
  }
  function afterProfile(data) {
    ++view.request; ++view.mediaRequest; ++view.guideRequest;
    view.settingsProfiles = false; view.settingsOrigin = null;
    ++view.pairingRequest; view.pairingOnboarding = false; view.pairingReady = false;
    view.source = null; view.channels = []; view.categories = []; view.nowNext = {}; clearPlaybackPresentation();
    applyBootstrap(data); view.manageProfiles = false; if (!view.profile) showProfiles(); else { openProfileContent(); refreshParental().catch(report); }
  }
  function profileSelectionBusy(value) {
    view.profileSelecting = value; busy(value);
    var controls = byId('profiles-view').querySelectorAll('button');
    for (var i = 0; i < controls.length; i++) controls[i].disabled = value;
    if (!value && view.screen === 'profiles') renderProfiles();
  }
  function selectExistingProfile(profile) {
    if (view.busy || view.profileSelecting) return Promise.resolve();
    var request = ++view.request; profileSelectionBusy(true); status(t('Preparing your profile…'));
    return afterLoadingPaint().then(function () {
      if (request !== view.request || view.screen !== 'profiles') throw cancelled();
      return query('profiles.select', { id: profile.id, source: profile.source || 'local' });
    }).then(function (data) {
      if (request !== view.request || view.screen !== 'profiles') return;
      profileSelectionBusy(false); afterProfile(data);
    }).catch(function (error) {
      if (request !== view.request || view.screen !== 'profiles') return;
      profileSelectionBusy(false); report(error);
    });
  }
  function showProfileLocation(target) {
    var cloud = byId('profile-location-cloud'); cloud.hidden = !cap('pairing');
    showScreen('profile-location', target === cloud && !cloud.hidden ? cloud : byId('profile-location-local'));
  }
  function showProfiles() { showScreen('profiles', false); renderProfiles(); focus(byId('profile-list').querySelector('button') || byId('add-profile')); }
  function renderProfiles() {
    var parent = byId('profile-list'); clear(parent);
    var localProfiles = view.profiles.some(function (profile) { return profile.source !== 'cloud'; });
    if (!localProfiles) view.manageProfiles = false;
    view.profiles.forEach(function (profile) {
      var node = button('', 'profile-card', function () { if (view.manageProfiles) manageProfile(profile); else selectExistingProfile(profile); });
      node.appendChild(element('span', 'profile-avatar', String(profile.name || '?').charAt(0).toUpperCase())); node.appendChild(element('span', 'profile-name', profile.name));
      node.appendChild(element('span', 'profile-origin', profile.source === 'cloud' ? t("Cloud profile") : t("Local profile")));
      node.disabled = view.manageProfiles && profile.source === 'cloud';
      if (profile.pinSet) node.appendChild(element('span', 'profile-lock', 'PIN')); parent.appendChild(node);
    });
    text(byId('manage-profiles'), view.manageProfiles ? t("Done") : t("Manage profiles")); byId('manage-profiles').hidden = !localProfiles; byId('skip-profile').hidden = !view.profile;
    byId('download-cloud').hidden = !cap('pairing') || view.manageProfiles;
    text(byId('profiles-message'), view.manageProfiles ? t("Choose a profile to manage.") : t("Choose a profile to continue"));
  }
  function showSetup() {
    if (!view.profile) { showProfiles(); return; }
    view.sourceSetup = false; text(byId('setup-title'), t('Set up {profile}', { profile: view.profile.name }));
    byId('setup-cloud').hidden = !cap('pairing'); showScreen('setup', byId('setup-source'));
  }
  function useDemo() {
    if (view.busy) return;
    var request = ++view.request;
    busy(true); status(t("Preparing Demo…"));
    query('sources.demo').then(function () { if (request === view.request) return refreshBootstrap(); }).then(function () {
      if (request !== view.request) return;
      busy(false); var config = view.sources.filter(function (row) { return row.id === 'demo'; })[0];
      if (!config) throw new Error(t("Could not prepare the Demo source."));
      return loadSource(config);
    }).catch(function (error) { if (request === view.request) { busy(false); report(error); } });
  }
  function profileForm(profile) {
    var record = dialog(profile ? t("Rename profile") : t("Add profile"));
    var name = editableInput(record.body, t("Profile name"), 'text', profile && profile.name, 80);
    var pin = profile ? null : pinInput(record.body, t("PIN (optional)"));
    dialogButton(record, t("Save"), function () {
      var args = { name: name.value }; if (profile) args.id = profile.id; else args.pin = pin.value;
      query(profile ? 'profiles.rename' : 'profiles.create', args).then(function (data) { closeDialog(false, record); if (profile) { applyBootstrap(data); renderProfiles(); } else afterProfile(data); }).catch(function (error) { text(record.error, message(error, t("Could not save the profile."))); });
    }, true);
    dialogButton(record, t("Cancel"), function () { closeDialog(true); }); focus(name);
  }
  function manageProfile(profile) {
    var record = dialog(profile.name), list = element('div', 'dialog-list'); record.body.appendChild(list);
    list.appendChild(button(t("Rename"), 'button', function () { closeDialog(false); profileForm(profile); }));
    list.appendChild(button(profile.pinSet ? t("Change or remove PIN") : t("Set a PIN"), 'button', function () {
      closeDialog(false); var form = dialog(t("Profile PIN"));
      var current = profile.pinSet ? pinInput(form.body, t("Current PIN")) : null;
      var next = pinInput(form.body, t("New PIN (leave blank to remove)"));
      dialogButton(form, t("Save"), function () { query('profiles.pin', { id: profile.id, currentPin: current ? current.value : '', pin: next.value }, true).then(function (data) { closeDialog(false, form); applyBootstrap(data); renderProfiles(); }).catch(function (error) { text(form.error, message(error, t("Could not change the PIN."))); }); }, true);
      dialogButton(form, t("Cancel"), function () { closeDialog(true); }); focus(current || next);
    }));
    list.appendChild(button(t("Delete profile"), 'button', function () { closeDialog(false); confirmAction(t("Delete profile?"), profile.name, function () { return query('profiles.delete', { id: profile.id }).then(function (data) { applyBootstrap(data); renderProfiles(); }); }); }));
    dialogButton(record, t("Back"), function () { closeDialog(true); }); focus(list.firstChild);
  }
  function sourceName(config) { return config.label || ({ m3u: t("M3U playlist"), xtream: 'Xtream Codes', stalker: 'Stalker / MAG' })[config.kind] || t("Source"); }
  function renderFields(config) {
    var metadata = validation.KIND_FIELDS[view.kind] || [], allowed = view.caps.sourceFields && view.caps.sourceFields[view.kind] || [];
    var parent = byId('source-fields'); fieldInputs = {}; clear(parent);
    metadata.forEach(function (field) {
      if (allowed.indexOf(field.key) < 0) return;
      var label = element('label', '', uiLabel(field.label)), input = element('input');
      input.id = 'source-field-' + field.key; input.type = field.password ? 'password' : 'text'; input.readOnly = true;
      input.required = !!field.required; input.maxLength = field.maxLength; input.autocomplete = 'off';
      input.setAttribute('autocapitalize', 'off'); input.setAttribute('spellcheck', 'false'); input.setAttribute('data-nav', ''); input.setAttribute('data-editable', '');
      if (field.key === 'playlistUrl' || field.key === 'host' || field.key === 'portal') {
        input.setAttribute('data-provider-url', ''); input.setAttribute('inputmode', 'url'); input.dir = 'ltr';
      }
      label.htmlFor = input.id; input.value = config && config.fields && config.fields[field.key] || '';
      parent.appendChild(label); parent.appendChild(input); fieldInputs[field.key] = input;
    });
    ['m3u', 'xtream', 'stalker'].forEach(function (kind) { byId('kind-' + kind).className = 'source-tab' + (kind === view.kind ? ' is-active' : ''); byId('kind-' + kind).setAttribute('aria-pressed', kind === view.kind ? 'true' : 'false'); });
  }
  function cancelSourceEdit() { view.editSource = null; byId('source-form').reset(); renderFields(); text(byId('source-form-title'), t("Add source")); text(byId('connect-source'), t("Connect and load channels")); byId('cancel-source-edit').hidden = true; }
  function editSource(config, focusProvider) {
    view.editSource = config; view.kind = config.kind; renderFields(config); byId('source-label').value = config.label || '';
    text(byId('source-form-title'), t("Edit source")); text(byId('connect-source'), t("Save and open")); byId('cancel-source-edit').hidden = false;
    focus(focusProvider && byId('source-fields').querySelector('[data-provider-url]') || byId('source-label'));
  }
  function renderSources() {
    var parent = byId('saved-sources'); clear(parent);
    view.sources.forEach(function (config) {
      var row = element('div', 'source-row');
      row.appendChild(button(sourceName(config), 'button source-open', function () { loadSource(config); }));
      row.appendChild(button(t("Edit"), 'button source-edit', function () { editSource(config); }));
      row.appendChild(button(t('Settings'), 'button source-edit', function () { sourceTools(config); }));
      row.appendChild(button(t("Delete"), 'button source-remove', function () {
        confirmAction(t("Delete source?"), sourceName(config), function () { return query('sources.remove', { id: config.id }).then(function (sources) {
          view.sources = array(sources); clearPlaybackPresentation(); if (view.source && view.source.id === config.id) view.source = null; renderSources(); status(t("Source removed."));
        }); });
      })); parent.appendChild(row);
    });
  }
  function showSources(fromSetup) {
    if (view.busy) return;
    if (!view.profile) { showProfiles(); return; }
    if (!view.sources.length && fromSetup !== true) { showSetup(); return; }
    view.sourceSetup = fromSetup === true;
    if (view.preview || view.player) stopPlayback(false);
    cancelSourceEdit(); showScreen('sources'); renderSources(); focus(byId('saved-sources').querySelector('button') || byId('kind-' + view.kind));
  }
  function sourceTools(config) {
    if (!view.source || view.source.id !== config.id) return loadSource(config).then(function () { if (view.source && view.source.id === config.id) sourceTools(view.source); });
    var record = dialog(sourceName(config)), list = element('div', 'dialog-list'); record.body.appendChild(list);
    list.appendChild(button(t('Source settings'), 'button', function () { sourceSettings(config); }));
    list.appendChild(button(t('Organize channels'), 'button', function () { openOrganization(config); }));
    list.appendChild(button(t('Hide categories'), 'button', function () {
      optionDialog(t('Hide categories'), [{value:'live',label:t('TV')},{value:'movie',label:t('Movies')},{value:'series',label:t('Series')}], null, function (kind) {
        closeDialog(false); return openCategoryVisibility(config, kind);
      });
    }));
    if (cap('guide')) list.appendChild(button(t('EPG mapping'), 'button', function () { openEpgMapping(config); }));
    dialogButton(record, t('Back'), function () { closeDialog(true, record); }); focus(list.firstChild);
  }
  function openEpgMapping(config) {
    var current = editorContext();
    return query('organization.get', {sourceId:config.id}).then(function (data) {
      if (!current()) return;
      var channels = array(data.channels), coverage, missingOnly = false;
      var record = pagedEditor(t('EPG mapping'), channels, function (channel) {
        if (!coverage) return channel.name;
        var state = coverage.channels[channel.id];
        var label = state === 'current' ? 'Current programme in cache' : state === 'outside' ? 'Programmes saved for other times' : coverage.inspected ? 'No cached programmes' : 'Cached EPG coverage unavailable';
        return channel.name + ' · ' + t(label);
      }, function (channel) { epgMapping(config, channel, channels, loadCoverage); });
      var summary = element('p', 'muted'); summary.setAttribute('role', 'status');
      record.body.insertBefore(summary, record.body.firstChild);
      var filter = button(t('Only channels without a current programme'), 'button', function () {
        missingOnly = !missingOnly;
        filter.setAttribute('aria-pressed', missingOnly ? 'true' : 'false');
        filter.classList.toggle('selected-option', missingOnly);
        repaint(false);
      });
      filter.setAttribute('aria-pressed', 'false'); filter.disabled = true;
      record.body.insertBefore(filter, summary.nextSibling);
      function repaint(keepPage) {
        record.rows = missingOnly && coverage ? channels.filter(function (channel) {
          var state = coverage.channels[channel.id];
          return state === 'outside' || (!state && coverage.inspected);
        }) : channels;
        record.repaint(keepPage);
      }
      function loadCoverage() {
        text(summary, t('Loading…'));
        query('guide.mapping.coverage', {sourceId:config.id}).catch(function () { return null; }).then(function (result) {
          if (record.closed) return;
          coverage = result && (result.inspected || Object.keys(result.channels).length) ? result : null;
          filter.disabled = !coverage;
          var status;
          if (filter.disabled) {
            missingOnly = false;
            filter.setAttribute('aria-pressed', 'false'); filter.classList.remove('selected-option');
            status = t('Cached EPG coverage unavailable');
          } else {
            var covered = channels.filter(function (channel) { return coverage.channels[channel.id] === 'current'; }).length;
            status = t(coverage.inspected ? '{covered} of {total} channels have a current programme' : 'Current programmes found on {covered} checked channels', {covered:covered,total:channels.length});
            if (coverage.latestStop) status += ' · ' + t('Latest cached programme ends {date}', {date:new Date(coverage.latestStop).toLocaleString(uiLanguage)});
          }
          if (result && result.lastRefreshFailed) status += ' · ' + t('Last EPG refresh failed.');
          text(summary, status);
          repaint(true);
        });
      }
      loadCoverage();
    }).catch(report);
  }
  function applyEditedCatalog(data) {
    var catalog = data && data.catalog;
    if (!catalog || !view.source || !catalog.source || catalog.source.id !== view.source.id) return;
    setCatalog(catalog, catalog.source);
    if (view.screen === 'catalog') { renderCategories(); renderChannels(); }
  }
  function editorContext() {
    var parent = dialogs[dialogs.length - 1], request = view.request, screen = view.screen;
    return function () { return request === view.request && screen === view.screen && (!parent || !parent.closed); };
  }
  function openOrganization(config) {
    var current = editorContext();
    return query('organization.get', {sourceId:config.id}).then(function (data) {
      if (!current()) return;
      var state = {config:config,data:data,saving:false};
      state.record = pagedEditor(t('Organize channels'), array(data.channels), function (channel) {
        return channel.name + (array(state.data.organization.hidden).indexOf(channel.id) >= 0 ? ' · ' + t('Hidden') : '');
      }, function (channel) { editOrganizedChannel(state, channel); });
      dialogButton(state.record, t('New group'), function () { editChannelGroup(state); });
      dialogButton(state.record, t('Groups'), function () {
        var record = pagedEditor(t('Groups'), array(state.data.organization.groups), function (group) { return group.name; }, function (group) { editChannelGroup(state, group); }, t('Group name'));
        state.groupsRecord = record;
      });
    }).catch(report);
  }
  function saveOrganization(state, organization, record) {
    if (state.saving) return Promise.resolve();
    state.saving = true;
    return query('organization.set', {sourceId:state.config.id,organization:organization}).then(function (data) {
      applyEditedCatalog(data);
      if (state.record.closed) return;
      state.data = data; state.record.rows = array(data.channels); state.record.repaint(true);
      if (state.groupsRecord && !state.groupsRecord.closed) { state.groupsRecord.rows = array(data.organization.groups); state.groupsRecord.repaint(true); }
      if (record) closeDialog(false, record); return true;
    }).catch(function (error) { text((record || state.record).error, message(error)); return false; }).then(function (saved) { state.saving = false; return saved; });
  }
  function organizationCopy(state) { return JSON.parse(JSON.stringify(state.data.organization)); }
  function editOrganizedChannel(state, channel) {
    var record = dialog(channel.name), name = editableInput(record.body, t('Channel name'), 'text', channel.name, 240);
    record.body.appendChild(element('p', 'muted', t('Empty restores the provider name')));
    dialogButton(record, t('Save'), function () {
      var next = organizationCopy(state), value = name.value.trim(); next.names = next.names || {};
      if (value) next.names[channel.id] = value; else delete next.names[channel.id]; saveOrganization(state, next, record);
    }, true);
    var hidden = array(state.data.organization.hidden).indexOf(channel.id) >= 0;
    dialogButton(record, t(hidden ? 'Show channel' : 'Hide channel'), function () {
      var next = organizationCopy(state); next.hidden = array(next.hidden).filter(function (id) { return id !== channel.id; });
      if (!hidden) next.hidden.push(channel.id); saveOrganization(state, next, record);
    });
    [-1, 1].forEach(function (delta) {
      var index = state.data.channels.map(function (row) { return row.id; }).indexOf(channel.id), target = index + delta;
      var move = dialogButton(record, t(delta < 0 ? 'Move up' : 'Move down'), function () {
        var next = organizationCopy(state), order = state.data.channels.map(function (row) { return row.id; });
        order[index] = order[target]; order[target] = channel.id; next.order = order; saveOrganization(state, next, record);
      }); move.disabled = target < 0 || target >= state.data.channels.length;
    });
    dialogButton(record, t('Groups'), function () {
      var next = organizationCopy(state), groups = array(next.groups);
      var groupRecord = pagedEditor(t('Groups'), groups, function (group) { return (array(group.channels).indexOf(channel.id) >= 0 ? '✓ ' : '') + group.name; }, function (group, picker) {
        var ids = array(group.channels), index = ids.indexOf(channel.id); if (index < 0) ids.push(channel.id); else ids.splice(index, 1); group.channels = ids; picker.repaint(true);
      }, t('Group name'));
      dialogButton(groupRecord, t('Save'), function () { saveOrganization(state, next, groupRecord).then(function () { if (!groupRecord.closed) return; closeDialog(false, record); }); }, true);
    });
    dialogButton(record, t('Back'), function () { closeDialog(true, record); }); focus(name);
  }
  function editChannelGroup(state, group) {
    var record = dialog(t(group ? 'Group name' : 'New group')), input = editableInput(record.body, t('Group name'), 'text', group ? group.name : '', 200);
    dialogButton(record, t('Save'), function () {
      if (!input.value.trim()) return;
      var next = organizationCopy(state), groups = array(next.groups);
      if (group) groups.forEach(function (row) { if (row.id === group.id) row.name = input.value.trim(); });
      else groups.push({id:'tvbro.group.' + core.newSourceId(),name:input.value.trim(),channels:[]});
      next.groups = groups; saveOrganization(state, next, record);
    }, true);
    if (group) dialogButton(record, t('Delete'), function () {
      confirmAction(t('Delete group?'), t('Channels stay in your source.'), function () {
        var next = organizationCopy(state); next.groups = array(next.groups).filter(function (row) { return row.id !== group.id; });
        return saveOrganization(state, next).then(function (saved) { if (saved) { closeDialog(false); closeDialog(false, record); } else throw new Error(state.record.error.textContent); });
      });
    });
    dialogButton(record, t('Back'), function () { closeDialog(true, record); }); focus(input);
  }
  function openCategoryVisibility(config, kind) {
    var current = editorContext();
    return query('organization.get', {sourceId:config.id,kind:kind}).then(function (data) {
      if (!current()) return;
      var hidden = array(data.hiddenCategoryIds).slice();
      var record = pagedEditor(t('Hide categories'), array(data.categories), function (category) { return (category.title || category.name) + (hidden.indexOf(category.id) >= 0 ? ' · ' + t('Hidden') : ''); }, function (category, picker) {
        var index = hidden.indexOf(category.id); if (index < 0) hidden.push(category.id); else hidden.splice(index, 1); picker.repaint(true);
      }, t('Categories'));
      dialogButton(record, t('Save'), function () {
        if (record.saving) return; record.saving = true;
        query('organization.set', {sourceId:config.id,kind:kind,hiddenCategoryIds:hidden}).then(function (updated) { applyEditedCatalog(updated); closeDialog(false, record); }).catch(function (error) { record.saving = false; text(record.error, message(error)); });
      }, true);
    }).catch(report);
  }
  function sourceSettings(config) {
    var current = editorContext();
    return query('sourceSettings.get', {sourceId:config.id}).then(function (data) {
      if (!current()) return;
      var record = dialog(t('Source settings'), true), inputs = [], urls = [];
      if (data.expiry) {
        var expiry = data.expiry, expiryText = expiry.kind === 'unlimited' ? t('Unlimited') : expiry.date ? new Date(expiry.date).toLocaleDateString() : t('Expiry date unavailable');
        record.body.appendChild(element('p', 'muted', t('Playlist expiry') + ': ' + expiryText));
        if (expiry.notice) record.body.appendChild(element('p', 'source-expiry-notice', t(expiry.notice === 'expired' ? 'Your playlist has expired.' : 'Your playlist expires on {date}.', {date:expiryText})));
      }
      array(data.fields).forEach(function (field) {
        var current = field.value == null ? (field.scope === 'fields' ? (data.values || config.fields || {})[field.key] : (data.settings || {})[field.key]) : field.value;
        if (field.type === 'urls') {
          var container = element('div', 'source-guide-fields'); record.body.appendChild(container);
          function addUrl(value) { var input = editableInput(container, t('EPG URL (optional)') + ' ' + (urls.length + 1), 'text', value, 4096); urls.push(input); }
          (Array.isArray(current) ? current : String(current || '').split(/\r?\n/)).filter(function (value) { return !!value; }).slice(0, 8).forEach(addUrl);
          if (!urls.length) addUrl('');
          record.body.appendChild(element('p', 'field-hint', t('Clear a URL to remove that guide. Guides are tried in this order.')));
          var add = button(t('Add guide'), 'button', function () { if (urls.length < (field.maxItems || 8)) { addUrl(''); focus(urls[urls.length - 1]); } add.disabled = urls.length >= (field.maxItems || 8); });
          record.body.appendChild(add); add.disabled = urls.length >= (field.maxItems || 8);
          inputs.push({field:field,read:function () { return urls.map(function (input) { return input.value.trim(); }).filter(function (value) { return !!value; }).join('\n'); }});
        } else if (field.type === 'select' && Array.isArray(field.options)) {
          function optionLabel(option) {return field.key === 'expiryReminderDays' ? option.value === 0 ? t('Off') : t('{days} days before',{days:option.value}) : uiLabel(option.label);}
          var value = current, row = button('', 'setting-row', function () {
            optionDialog(uiLabel(field.label), field.options.map(function (option) { return {value:option.value,label:optionLabel(option)}; }), value, function (next) { value = next; update(); return Promise.resolve(); });
          });
          function update() { var selected = field.options.filter(function (option) { return option.value === value; })[0]; text(row, uiLabel(field.label) + ': ' + (selected ? optionLabel(selected) : t('Default'))); }
          update(); record.body.appendChild(row); inputs.push({field:field,read:function () { return value; }});
        } else if (field.type === 'text' || field.type === 'number') {
          var input = editableInput(record.body, uiLabel(field.label), 'text', current == null ? '' : String(current), field.maxLength || 4096);
          if (field.type === 'number' && !(field.min < 0)) input.setAttribute('inputmode', 'numeric');
          inputs.push({field:field,read:function () { return input.value.trim(); }});
        }
      });
      dialogButton(record, t('Save'), function () {
        if (record.saving) return;
        var settings = {}, fields = {};
        inputs.forEach(function (entry) { (entry.field.scope === 'fields' ? fields : settings)[entry.field.key] = entry.read(); });
        record.saving = true;
        query('sourceSettings.set', {sourceId:config.id,settings:settings,fields:fields}).then(function (updated) {
          applyEditedCatalog(updated); return Promise.all([query('sources.list'),query('sources.catalog')]);
        }).then(function (data) { view.sources = array(data[0]); applyEditedCatalog({catalog:data[1]}); if (view.screen === 'sources') renderSources(); closeDialog(false, record); }).catch(function (error) { record.saving = false; text(record.error, message(error)); });
      }, true);
      dialogButton(record, t('Back'), function () { closeDialog(true, record); }); focus(record.body.querySelector('[data-nav]') || record.actions.firstChild);
    }).catch(report);
  }
  function epgMapping(config, channel, channels, loadCoverage) {
    var current = editorContext();
    return query('guide.mapping.get', {sourceId:config.id,channelId:channel.id,limit:40}).then(function (data) {
      if (!current()) return;
      var record = dialog(t('EPG mapping') + ' · ' + channel.name, true), selected = data.override || {}, revision = 0;
      var selection = element('p', 'muted'); record.body.appendChild(selection);
      var bulk;
      function updateSelection() {
        text(selection, selected.guideChannelId ? t('Selected guide channel: {id}', {id:selected.guideChannelId}) : t('Automatic matching'));
        if (bulk) bulk.disabled = !selected.guideId;
      }
      updateSelection();
      record.body.appendChild(button(t('Automatic matching'), 'button', function () { selected = {}; updateSelection(); }));
      var offset = editableInput(record.body, t('Time correction in minutes'), 'text', String((data.override || {}).offsetMinutes || 0), 6); offset.setAttribute('inputmode', 'numeric');
      record.body.appendChild(element('p', 'field-hint', t('Positive values move programmes later; negative values move them earlier.')));
      var search = editableInput(record.body, t('Find a guide channel by name or ID'), 'search', '', 200), list = element('div', 'dialog-list'); record.body.appendChild(list);
      function renderCandidates(rows) {
        clear(list); array(rows).slice(0, 40).forEach(function (candidate) {
          list.appendChild(button(candidate.name + ' · ' + candidate.guideLabel + ' · ' + candidate.channelId, 'button editor-item', function () { selected = candidate; selected.guideChannelId = candidate.channelId; updateSelection(); }));
        });
      }
      if (!data.available || !array(data.channels).length) record.body.appendChild(element('p', 'muted', t('No XMLTV channel catalogue is cached yet. Refresh the guide first.')));
      renderCandidates(data.channels);
      var timer = null;
      search.addEventListener('input', function () {
        window.clearTimeout(timer); var current = ++revision;
        timer = window.setTimeout(function () {
          timer = null; if (record.closed) return;
          query('guide.mapping.get', {sourceId:config.id,channelId:channel.id,query:search.value,limit:40}).then(function (result) { if (!record.closed && current === revision) renderCandidates(result.channels); }).catch(function (error) { if (!record.closed && current === revision) text(record.error, message(error)); });
        }, 180);
      });
      function validOffset() {
        if (/^-?\d+$/.test(offset.value.trim()) && Math.abs(Number(offset.value)) <= 1440) return true;
        text(record.error, t('Enter whole minutes between −1440 and 1440.')); return false;
      }
      function save(additional, picker) {
        if (record.saving || !validOffset()) return;
        record.saving = true;
        var correction = {sourceId:config.id,channelId:channel.id,guideId:selected.guideId || null,guideChannelId:selected.guideChannelId || null,offsetMinutes:Number(offset.value)};
        if (additional) correction.additionalChannelIds = additional;
        query('guide.mapping.set', correction).then(function () {
          view.guideData = Object.create(null); view.guideDataOrder = []; view.guideDataRange = ''; view.nowNext = {}; view.nowNextAt = Object.create(null);
          if (picker) closeDialog(false, picker);
          closeDialog(false, record); if (view.screen === 'catalog' && view.source && view.source.id === config.id) renderChannels();
          if (loadCoverage) loadCoverage();
        }).catch(function (error) { record.saving = false; text(picker && !picker.closed ? picker.error : record.error, message(error)); });
      }
      dialogButton(record, t('Save'), function () { save(); }, true);
      if (channels && channels.length > 1) {
        bulk = dialogButton(record, t('Apply correction to other channels'), function () {
          if (record.saving || !validOffset()) return;
          var chosen = Object.create(null);
          var picker = pagedEditor(t('Apply correction to other channels'), channels.filter(function (row) { return row.id !== channel.id; }), function (row) { return row.name; }, function (row) {
            if (chosen[row.id]) delete chosen[row.id]; else chosen[row.id] = true;
            updateConfirm();
          }, null, function (row) { return chosen[row.id] === true; });
          picker.body.insertBefore(element('p', 'muted', t('This channel and the channels you select will use this guide channel and time correction.')), picker.body.firstChild);
          var confirm = dialogButton(picker, '', function () { save(Object.keys(chosen), picker); }, true);
          function updateConfirm() {
            var count = Object.keys(chosen).length;
            confirm.disabled = count === 0;
            text(confirm, count ? t('Save for {count} channels', {count:count + 1}) : t('Save'));
          }
          updateConfirm();
        });
        updateSelection();
      }
      dialogButton(record, t('Back'), function () { window.clearTimeout(timer); closeDialog(true, record); }); focus(offset);
    }).catch(report);
  }
  function searchProgrammes() {
    if (!view.source) return;
    var source = view.source, record = dialog(t('Search programmes'), true), revision = 0, timer = null;
    record.body.appendChild(element('p', 'muted', t('Searches the guide already loaded on this TV.')));
    var input = editableInput(record.body, t('Search programmes'), 'search', '', 200), list = element('div', 'dialog-list'); record.body.appendChild(list);
    function search() {
      window.clearTimeout(timer); var current = ++revision; clear(list); if (!input.value.trim()) return;
      timer = window.setTimeout(function () {
        timer = null; if (record.closed) return;
        query('guide.search', {sourceId:source.id,query:input.value,limit:40}).then(function (data) {
          if (record.closed || current !== revision) return;
          array(data.programmes).slice(0, 40).forEach(function (entry) {
            list.appendChild(button(entry.programme.title + ' · ' + entry.channel.name + ' · ' + new Date(entry.programme.start).toLocaleDateString() + ' ' + clock(entry.programme.start), 'button editor-item', function () { showProgramme(entry.programme, entry.channel); }));
          });
          text(record.error, list.firstChild ? '' : t('No programmes in this time range.'));
        }).catch(function (error) { if (!record.closed && current === revision) text(record.error, message(error)); });
      }, 180);
    }
    input.addEventListener('input', search); dialogButton(record, t('Back'), function () { window.clearTimeout(timer); closeDialog(true, record); }); focus(input);
  }
  function chooseBackupPath(exporting) {
    return new Promise(function (resolve, reject) {
      var record = dialog(t(exporting ? 'Choose backup folder' : 'Choose backup file'), true, function () { reject(cancelled()); });
      var location = element('p', 'muted backup-location'), list = element('div', 'dialog-list'), entries = [], path = '', page = 0, revision = 0;
      record.body.appendChild(location); record.body.appendChild(list);
      function finish(value) { closeDialog(false, record); resolve(value); }
      function repaint() {
        clear(list); var pages = Math.max(1, Math.ceil(entries.length / 40)); page = Math.max(0, Math.min(page, pages - 1));
        entries.slice(page * 40, (page + 1) * 40).forEach(function (entry) {
          var directory = entry.isDirectory === true || entry.label != null;
          var row = button((directory ? '▸ ' : '') + (entry.name || entry.label), 'button editor-item', function () { if (directory) load(entry.path || entry.label); else finish(entry.path); });
          row.disabled = !directory && entry.size > 32 * 1024 * 1024; list.appendChild(row);
        });
        previous.disabled = page === 0; next.disabled = page + 1 >= pages; up.disabled = !path; if (choose) choose.disabled = !path;
      }
      function load(nextPath) {
        var current = ++revision; text(record.error, t('Loading…'));
        query('backup.files.list', nextPath ? {path:nextPath} : {}).then(function (data) {
          if (record.closed || revision !== current) return;
          path = data.path || ''; page = 0;
          entries = array(data.entries || data.storages).filter(function (entry) { return entry.label != null || entry.isDirectory || !exporting && /\.tvbro$/i.test(entry.name); });
          text(location, path); text(record.error, data.truncated ? t('Only the first 200 entries are shown. Open a folder to narrow the list.') : ''); repaint(); focus(list.firstChild || choose || up);
        }).catch(function (error) { if (!record.closed && revision === current) { text(record.error, message(error)); focus(up.disabled ? record.actions.lastChild : up); } });
      }
      var up = dialogButton(record, t('Up'), function () { var slash = path.lastIndexOf('/'); load(slash < 0 ? '' : path.slice(0,slash)); });
      var previous = dialogButton(record, t('Previous'), function () { page--; repaint(); focus(list.firstChild); });
      var next = dialogButton(record, t('Next'), function () { page++; repaint(); focus(list.firstChild); });
      var choose = exporting ? dialogButton(record, t('Use this folder'), function () { if (path) finish(path); }, true) : null;
      dialogButton(record, t('Back'), function () { closeDialog(true, record); }); repaint(); load('');
    });
  }
  function backupFlow(exporting) {
    chooseBackupPath(exporting).then(function (path) {
      var record = dialog(t(exporting ? 'Export encrypted backup' : 'Import encrypted backup'), true);
      record.body.appendChild(element('p', 'muted backup-location', path));
      var filename = exporting ? editableInput(record.body, t('File name'), 'text', 'TVBro-' + new Date().toISOString().slice(0,10) + '.tvbro', 100) : null;
      var password = editableInput(record.body, t('Backup password'), 'password', '', 4096);
      var confirmation = exporting ? editableInput(record.body, t('Confirm password'), 'password', '', 4096) : null;
      record.body.appendChild(element('p', 'field-hint', t('Use a password with at least 8 characters.')));
      dialogButton(record, t(exporting ? 'Export encrypted backup' : 'Continue'), function () {
        if (record.saving) return;
        if (!record.archive && password.value.length < 8) { text(record.error, t('Use a password with at least 8 characters.')); return; }
        if (!record.archive && confirmation && password.value !== confirmation.value) { text(record.error, t('Passwords do not match.')); return; }
        record.saving = true; var secret = password.value; password.value = ''; if (confirmation) confirmation.value = '';
        text(record.error, t(exporting ? 'Encrypting backup…' : 'Reading encrypted backup…'));
        var ready = exporting ? record.archive ? Promise.resolve(record.archive) : query('backup.export', {password:secret}) : query('backup.import.read', {path:path}).then(function (data) { if (record.closed) throw cancelled(); return query('backup.inspect', {bytes:data.bytes,password:secret}); });
        ready.then(function (data) {
          secret = ''; if (record.closed) throw cancelled();
          if (exporting) {
            record.archive = data;
            return query('backup.export.save', {bytes:data.bytes,filename:filename.value,directoryPath:path}).then(function (saved) { closeDialog(false, record); status(t('Backup saved: {path}', {path:saved.path})); });
          }
          closeDialog(false, record); confirmBackupImport(data);
        }).catch(function (error) { secret = ''; record.saving = false; if (!record.closed && error.code !== 'ui_cancelled') text(record.error, message(error)); });
      }, true);
      dialogButton(record, t('Back'), function () { closeDialog(true, record); }); focus(filename || password);
    }).catch(report);
  }
  function confirmBackupImport(data) {
    var record = dialog(t('Import encrypted backup')), summary = data.summary || {};
    record.body.appendChild(element('p', 'muted', t('The backup adds recovery profiles. Your current profiles and settings stay as they are.')));
    record.body.appendChild(element('p', '', t('{profiles} profiles · {sources} sources · {favorites} favorites', {profiles:summary.profileCount || 0,sources:summary.sourceCount || 0,favorites:summary.favoriteCount || 0})));
    dialogButton(record, t('Add recovery profiles'), function () {
      if (record.saving) return; record.saving = true;
      query('backup.import', {token:data.token}).then(function () {
        closeAllDialogs(); return refreshBootstrap();
      }).then(function () { view.manageProfiles = false; showProfiles(); status(t('Recovery profiles added.')); }).catch(function (error) { record.saving = false; if (!record.closed) text(record.error, message(error)); else report(error); });
    }, true);
    dialogButton(record, t('Cancel'), function () { closeDialog(true, record); }); focus(record.actions.firstChild);
  }
  function loadSource(config) {
    cancelPlayerZap();
    if (view.busy) return Promise.resolve();
    var screen = view.screen;
    if (!view.source && (screen === 'sources' || screen === 'setup' || screen === 'home')) view.setupLoad = {config:config};
    if (view.caps.requiresHttpsProvider === true && hostedHttpSource(config)) {
      status(t('This provider uses HTTP. This TV version needs HTTPS. Ask your provider for an HTTPS address or use TVBro on Android, Windows or Samsung.'), true);
      focusSetupRecovery(); return Promise.resolve();
    }
    var request = ++view.request;
    busy(true); status(t("Loading source…") + ' ' + sourceName(config));
    return afterLoadingPaint().then(function () {
      if (request !== view.request) throw cancelled();
      return query('sources.load', { id: config.id, deferBackgroundRefresh: true });
    }).then(function (catalog) {
      if (request !== view.request) return;
      clearPlaybackPresentation(); setCatalog(catalog, config); busy(false); if (view.screen === screen) showHome();
      var notices = [], warnings = catalog.preparation && catalog.preparation.warnings || [];
      view.catalogPreparationWarningKey = warnings.length ? JSON.stringify(warnings) : '';
      if (warnings.length) notices.push(t('Some sections could not be loaded: {sections}. Available sections remain usable.', {
        sections:warnings.map(function (warning) { return warning.label && t(warning.label); }).filter(Boolean).join(', ')}));
      if (catalog.cachePersisted === false) notices.push(t("Could not save the channel list on this TV. It may need to download again next time."));
      if (catalog.expiry && catalog.expiry.notice) notices.push(t(catalog.expiry.notice === 'expired' ? 'Your playlist has expired.' : 'Your playlist expires on {date}.', {date:new Date(catalog.expiry.date).toLocaleDateString()}));
      if (notices.length) status(notices.join(' '), catalog.cachePersisted === false || catalog.expiry && catalog.expiry.notice === 'expired');
      query('sources.refresh', {sourceId:config.id}).catch(function (error) { if (request === view.request) report(error); });
    }).catch(function (error) {
      if (request !== view.request) return;
      busy(false); report(error, t("Could not load the source."));
      focusSetupRecovery();
    });
  }
  function focusSetupRecovery() {
    if (!view.setupLoad) return;
    focus(byId(!byId('setup-load-refresh').hidden ? 'setup-load-refresh' : !byId('setup-load-edit').hidden ? 'setup-load-edit' : 'setup-load-retry'));
  }
  function reloadSetupProfile() {
    var load = view.setupLoad, profile = view.profile;
    if (!load || !load.error || view.busy || !profile || profile.source !== 'cloud') return Promise.resolve();
    var previousError = load.message;
    ++view.request;
    load.reloading = true; busy(true); status(t('Downloading your profile…'));
    return afterLoadingPaint().then(function () {
      return query('pairing.download', {profileId:profile.id});
    }).then(function (data) {
      if (view.setupLoad !== load) return;
      if (!data || data.onboardingReady !== true || !array(data.sources).length) throw new Error(t('This profile has no usable playlists.'));
      applyBootstrap(data); busy(false);
      var config = view.sources.filter(function (row) { return row.id === view.activeSourceId; })[0] || view.sources[0];
      return loadSource(config);
    }).catch(function (error) {
      if (view.setupLoad !== load) return;
      load.reloading = false; busy(false);
      if (error.code === 'ui_cancelled') status(previousError, true);
      else report(error, t('Could not download the profile.'));
      focusSetupRecovery();
    });
  }
  function hostedHttpSource(config) {
    if (!config || !config.fields) return false;
    var fields = config.fields;
    if (config.kind === 'xtream') {
      var host = String(fields.host || '').trim();
      return !!host && !/^https:\/\//i.test(host);
    }
    if (config.kind !== 'm3u') return false;
    return [fields.playlistUrl, fields.epgUrl, fields.epgUrls].some(function (value) {
      return String(value || '').split(/\r?\n/).some(function (url) { return /^\s*http:/i.test(url); });
    });
  }
  function setCatalog(catalog, config) {
    view.source = catalog.source || config; view.categories = array(catalog.categories); view.channels = array(catalog.channels);
    if (catalog.capabilities) view.caps = catalog.capabilities;
    byId('home-recordings').hidden = !cap('recording'); updateRecordingControls();
    view.category = null; view.page = 0; view.liveFocusIndex = 0; view.nowNext = {}; view.nowNextAt = Object.create(null); view.guideFrom = 0; view.guideStartIndex = 0; view.guideFilter = null;
    view.guideData = Object.create(null); view.guideDataOrder = []; view.guideDataRange = ''; byId('channel-search').value = '';
    view.guideScrollRow = -1; guideRenderState = null;
    text(byId('source-title'), sourceName(view.source)); text(byId('home-source'), sourceName(view.source));
    byId('preview-panel').hidden = !cap('preview'); byId('show-guide').hidden = !cap('guide');
  }
  function showHome(focusId) {
    if (!view.source) { showSources(); return; }
    byId('home-trial').hidden = true;
    showScreen('home'); text(byId('home-source'), sourceName(view.source));
    renderHistory(byId('home-history-list'), view.history); byId('home-history').hidden = !view.history.length;
    query('history.list').then(function (data) { view.history = array(data); if (view.screen === 'home') { renderHistory(byId('home-history-list'), view.history); byId('home-history').hidden = !view.history.length; } }).catch(report);
    focus(byId(focusId || 'home-live'));
    refreshHomeTrial(false);
  }
  function showLive() {
    if (!view.source || view.screen === 'catalog') return;
    showScreen('catalog'); renderCategories(); renderChannels();
    var pane = byId('category-list').parentNode;
    focus(firstLiveChannel() || pane.lastCategory || pane.querySelector('[aria-pressed="true"]'));
    if (!usesLiveGuide()) loadNowNext(view.filtered.slice(view.page * livePageSize, (view.page + 1) * livePageSize));
  }
  function focusedLiveChannel() {
    var active = document.activeElement, id = active && active.getAttribute && active.getAttribute('data-channel-id');
    if (id !== null && id !== undefined) {
      for (var i = 0; i < view.filtered.length; i++) if (String(view.filtered[i].id) === String(id)) return view.filtered[i];
    }
    var index = Math.max(0, Math.min(Number(view.liveFocusIndex) || 0, Math.max(0, view.filtered.length - 1)));
    return view.filtered[index] || null;
  }
  function recordCurrentChannel() {
    if (view.recordingActive) return Promise.resolve();
    var channel = view.player && view.playingState.isLive ? view.channel : focusedLiveChannel();
    return channel ? startRecording(channel) : Promise.resolve();
  }
  function updateRecordingControls() {
    if (byId('record-current-channel')) byId('record-current-channel').hidden = !cap('recording') || view.recordingActive;
    if (byId('player-record')) byId('player-record').hidden = view.recordingActive || !cap('recording');
  }
  function usesLiveGuide() { return cap('guide') && view.guideVisible; }
  function firstLiveChannel() { return usesLiveGuide() ? byId('guide-grid').querySelector('.guide-channel[data-nav]') : byId('channel-list').querySelector('button'); }
  function renderCategories() {
    var list = byId('category-list');
    renderCategoryMenu(list, view.categories, view.category, t('All channels'), function (id) {
      if (id === view.category && view.page === 0 && !searchTimer) { focus(firstLiveChannel()); return; }
      window.clearTimeout(searchTimer); searchTimer = null;
      list.parentNode.browseFocus = null;
      view.category = id; view.page = 0; renderChannels(); focus(firstLiveChannel());
      if (!usesLiveGuide()) loadNowNext(view.filtered.slice(0, livePageSize));
    });
  }
  function renderCategoryMenu(list, categories, selectedId, allLabel, select) {
    var pinned = list.previousElementSibling, pane = list.parentNode, active = document.activeElement;
    var sameSource = pane.categorySource === view.source, scroll = sameSource ? list.scrollTop : 0;
    var cursorId = sameSource && pane.lastCategory && pane.lastCategory.getAttribute('data-category-id');
    var restoreFocus = active && pane.contains(active);
    if (!sameSource) pane.browseFocus = null;
    pane.categorySource = view.source; pane.lastCategory = null;
    clear(pinned); clear(list);
    function add(parent, id, label) {
      var selected = id === selectedId, key = JSON.stringify(id);
      var row = button('', 'button category-button' + (selected ? ' is-active' : ''), function () {
        var previous = pane.querySelector('[aria-pressed="true"]');
        if (previous !== row) {
          if (previous) { previous.classList.remove('is-active'); previous.setAttribute('aria-pressed', 'false'); }
          row.classList.add('is-active'); row.setAttribute('aria-pressed', 'true');
        }
        focus(row); select(id);
      });
      var tagged = id === null ? null : /^\s*(?:\|([A-Z0-9]{2,5})\||([A-Z0-9]{2,5})\||\[([A-Z0-9]{2,5})\])\s*(\S[\s\S]*)$/.exec(label);
      if (id === null) {
        var icon = element('span', 'category-icon', '▦');
        icon.setAttribute('aria-hidden', 'true'); row.appendChild(icon);
      }
      row.appendChild(element('span', 'category-name', tagged ? tagged[4] : label));
      if (tagged) row.appendChild(element('span', 'category-tag', tagged[1] || tagged[2] || tagged[3]));
      row.setAttribute('aria-label', label); row.title = label;
      row.setAttribute('aria-pressed', selected ? 'true' : 'false');
      row.setAttribute('data-category-id', key);
      row.addEventListener('focus', function () { pane.lastCategory = row; });
      if (key === cursorId) pane.lastCategory = row;
      parent.appendChild(row);
    }
    add(pinned, null, allLabel);
    categories.forEach(function (category) { add(list, category.id, category.title || category.name); });
    list.scrollTop = scroll;
    if (restoreFocus) focus(pane.lastCategory || pane.querySelector('[aria-pressed="true"]'));
  }
  function renderChannels(retainGuidePosition) {
    window.clearTimeout(channelNowNextTimer); channelNowNextTimer = null;
    var term = byId('channel-search').value.toLowerCase(), parent = byId('channel-list');
    var filter = JSON.stringify([view.source && view.source.id, view.category, term]);
    if (filter !== view.guideFilter || view.filteredCatalog !== view.channels) {
      var selectedCategory = view.categories.filter(function (category) { return category.id === view.category; })[0], members = null;
      if (selectedCategory && Array.isArray(selectedCategory.channelIds)) { members = Object.create(null); selectedCategory.channelIds.forEach(function (id) { members[id] = true; }); }
      view.filtered = view.category === null && !term ? view.channels : view.channels.filter(function (channel) {
        return (view.category === null || (members ? members[channel.id] === true : channel.categoryId === view.category)) && (!term || String(channel.name).toLowerCase().indexOf(term) >= 0 || String(channel.number || '').indexOf(term) >= 0);
      });
      view.filteredCatalog = view.channels; view.guideFilter = filter;
      view.liveFocusIndex = 0;
      if (!retainGuidePosition) { view.guideStartIndex = 0; view.guideScrollRow = -1; byId('guide-grid').scrollTop = 0; }
      else {view.guideStartIndex = Math.min(view.guideStartIndex,Math.max(0,view.filtered.length - guideWindowSize));byId('guide-grid').scrollTop = Math.min(byId('guide-grid').scrollTop,Math.max(0,view.filtered.length - 1) * guideRowHeight);}
    }
    var pages = Math.max(1, Math.ceil(view.filtered.length / livePageSize)); view.page = Math.max(0, Math.min(view.page, pages - 1));
    clear(parent); var start = view.page * livePageSize, end = Math.min(start + livePageSize, view.filtered.length);
    if (!usesLiveGuide()) for (var i = start; i < end; i++) appendChannel(view.filtered[i], i, parent);
    byId('channel-empty').hidden = !!view.filtered.length; byId('channel-list').hidden = !view.filtered.length;
    byId('previous-page').disabled = view.page === 0; byId('next-page').disabled = view.page + 1 >= pages;
    text(byId('page-label'), (view.page + 1) + ' / ' + pages); text(byId('channel-count'), t('{count} channels', { count: view.filtered.length })); text(byId('category-title'), t("All channels"));
    view.categories.forEach(function (category) { if (category.id === view.category) text(byId('category-title'), category.title || category.name); }); byId('clear-channel-search').hidden = !term; updateLockButtons();
    syncLiveGuide();
  }
  function activateChannel(channel) {
    if (cap('preview') && !(view.preview && view.channel && view.channel.id === channel.id && (!previewStart || previewStart.pending || previewStart.ready))) previewChannel(channel);
    else playContent({ channel: channel, sourceId: view.source.id });
  }
  function appendChannel(channel, index, parent) {
    var node = button('', 'button channel-row' + (view.channel && view.channel.id === channel.id && view.preview ? ' is-playing' : ''), function () { activateChannel(channel); }); node.id = 'channel-row-' + index; node.setAttribute('data-channel-id', channel.id); node.setAttribute('data-live-index', String(index)); node.appendChild(element('span', 'channel-number', channel.number || index + 1));
    if (channel.logo) image(channel.logo, 'channel-logo', node);
    var copy = element('span', 'channel-copy'); copy.appendChild(element('span', 'channel-name', channel.name));
    var programme = view.nowNext[channel.id] && view.nowNext[channel.id].now;
    if (programme) copy.appendChild(element('span', 'channel-programme', programme.title)); node.appendChild(copy); parent.appendChild(node);
  }
  function refreshChannelRows() {
    var rows = byId('channel-list').querySelectorAll('[data-channel-id]');
    for (var i = 0; i < rows.length; i++) {
      var row = rows[i], id = row.getAttribute('data-channel-id'), copy = row.querySelector('.channel-copy'), programme = view.nowNext[id] && view.nowNext[id].now;
      row.classList.toggle('is-playing', !!(view.preview && view.channel && String(view.channel.id) === id));
      var label = row.querySelector('.channel-programme');
      if (programme) { if (!label) { label = element('span', 'channel-programme'); copy.appendChild(label); } text(label, programme.title); }
      else if (label) copy.removeChild(label);
    }
    var guideRows = byId('guide-grid').querySelectorAll('.guide-channel[data-channel-id]');
    for (var j = 0; j < guideRows.length; j++) guideRows[j].classList.toggle('is-playing', !!(view.preview && view.channel && String(view.channel.id) === guideRows[j].getAttribute('data-channel-id')));
  }
  function page(delta) { window.clearTimeout(searchTimer); searchTimer = null; view.page += delta; renderChannels(); focus(byId('channel-list').querySelector('button')); loadNowNext(view.filtered.slice(view.page * livePageSize, (view.page + 1) * livePageSize)); }
  function loadNowNext(channels) {
    channels = visibleNowNextChannels(channels);
    var loadedAt = view.nowNextAt || (view.nowNextAt = Object.create(null)), now = Date.now();
    channels = channels.filter(function (channel) { return !loadedAt[channel.id] || now - loadedAt[channel.id] >= 60000; });
    if (!cap('guide') || !channels.length) { ++view.nowNextRequest; return; }
    var request = view.request, source = view.source, pageIndex = view.page, category = view.category, search = byId('channel-search').value;
    var key = JSON.stringify([request, source && source.id, pageIndex, category, search, channels.map(function (channel) { return channel.id; })]);
    if (nowNextStart && nowNextStart.key === key && nowNextStart.ticket === view.nowNextRequest) return nowNextStart.promise;
    var ticket = ++view.nowNextRequest, start = { key: key, ticket: ticket }; nowNextStart = start;
    function current() { return ticket === view.nowNextRequest && request === view.request && source === view.source && pageIndex === view.page && category === view.category && search === byId('channel-search').value && view.screen === 'catalog'; }
    start.promise = query('guide', { channels: channels, from: new Date().toISOString(), to: new Date(Date.now() + 4 * 3600000).toISOString() }).then(function (data) {
      if (!current()) return;
      view.nowNext = Object.assign({}, view.nowNext);
      channels.forEach(function (channel) { delete view.nowNext[channel.id]; });
      Object.assign(view.nowNext, data.nowNext || {});
      channels.forEach(function (channel) { loadedAt[channel.id] = Date.now(); });
      refreshChannelRows(); renderNowNext();
    }).catch(function () { if (current() && view.statusStage === 'guide-download') status(''); }).then(function () { if (nowNextStart === start) nowNextStart = null; });
    return start.promise;
  }
  function visibleNowNextChannels(channels) {
    var list = byId('channel-list'), bounds = list.getBoundingClientRect(), rows = list.querySelectorAll('[data-channel-id]');
    var visibleIds = Object.create(null), count = 0;
    for (var i = 0; i < rows.length && count < 12; i++) {
      var rect = rows[i].getBoundingClientRect();
      if (rect.bottom > bounds.top && rect.top < bounds.bottom) { visibleIds[rows[i].getAttribute('data-channel-id')] = true; count++; }
    }
    return (count ? channels.filter(function (channel) { return visibleIds[channel.id]; }) : channels).slice(0, 12);
  }
  function onChannelListScroll() {
    if (view.screen !== 'catalog' || usesLiveGuide() || view.player) return;
    window.clearTimeout(channelNowNextTimer);
    var request = view.request, pageIndex = view.page;
    channelNowNextTimer = window.setTimeout(function () {
      channelNowNextTimer = null;
      if (request === view.request && pageIndex === view.page && view.screen === 'catalog' && !usesLiveGuide() && !view.player) loadNowNext(view.filtered.slice(pageIndex * livePageSize, (pageIndex + 1) * livePageSize));
    }, 180);
  }
  function renderNowNext() {
    [byId('preview-now-next'), byId('player-now-next')].forEach(function (node) {
      clear(node); var line = view.channel && view.nowNext[view.channel.id]; if (!line) return;
      ['now', 'next'].forEach(function (key) { if (line[key]) { var row = element('p', 'now-next'); row.appendChild(element('span', 'muted', key === 'now' ? t("Now") : t("Next"))); row.appendChild(element('span', '', line[key].title)); node.appendChild(row); } });
    });
    var panel = dialogs[dialogs.length - 1];
    if (panel && panel.followsPlayback) panel.renderChannels();
  }
  function previewRect() { var r = byId('preview-slot').getBoundingClientRect(); return { x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height) }; }
  function fullRect() { return { x: 0, y: 0, width: window.innerWidth, height: window.innerHeight }; }
  function nativeRect(rect) {
    var node = byId('native-player'); node.style.left = rect.x + 'px'; node.style.top = rect.y + 'px'; node.style.width = rect.width + 'px'; node.style.height = rect.height + 'px';
    if (window.TVBroSamsungViewport) window.TVBroSamsungViewport.setPreviewRect(rect);
  }
  function cancelPreviewIdleTimer() { window.clearTimeout(previewIdleTimer); previewIdleTimer = null; }
  function showPreviewIdle() {
    byId('preview-placeholder').hidden = false;
    text(byId('preview-placeholder'), t('Choose a channel to preview live TV.'));
    text(byId('preview-title'), t('Preview'));
    text(byId('preview-status'), '');
    text(byId('preview-hint'), t('OK — start preview'));
  }
  function idlePreviewChannel() {
    var state = view.playingState || {};
    return view.screen === 'catalog' && view.preview && !view.player && !view.busy &&
      !document.hidden && !dialogs.length && byId('channel-search').readOnly && !byId('channel-search').value &&
      previewStart && previewStart.ready && !previewStart.pending &&
      state.playing && !state.buffering && !state.error ? view.channel : null;
  }
  function syncPreviewIdleTimer() {
    var channel = idlePreviewChannel();
    if (!channel) { cancelPreviewIdleTimer(); return; }
    // Playback notifications must not postpone an otherwise idle viewer.
    if (previewIdleTimer !== null) return;
    var request = view.playbackRequest, sourceId = view.sourceId;
    previewIdleTimer = window.setTimeout(function () {
      previewIdleTimer = null;
      var current = idlePreviewChannel();
      if (current && current.id === channel.id && sourceId === view.sourceId && request === view.playbackRequest) {
        playContent({ channel: current, sourceId: sourceId });
      }
    }, 30000);
  }
  function resetPreviewIdleTimer(event) {
    cancelPreviewIdleTimer(); syncPreviewIdleTimer();
    if (event && event.type === 'focusin' && view.player) updatePlayerHint(view.playingState);
  }
  function loadSelectedChannelGuide(channel, sourceId, request) {
    var line = view.source && view.source.id === sourceId && view.nowNext[channel.id];
    if (line && line.now && Date.parse(line.now.stop)>Date.now()) return;
    query('guide.selected', {channelId: channel.id, sourceId: sourceId}).then(function (rows) {
      if (request !== view.playbackRequest || view.sourceId !== sourceId || !rows.length) return;
      var at = Date.now(), current = view.nowNext[channel.id] || {};
      if (current.now && Date.parse(current.now.stop)>at && view.source && view.source.id === sourceId) return;
      var programmes = array(view.guideData && view.guideData[channel.id]);
      rows.forEach(function (row) {
        var start=Date.parse(row.start), stop=Date.parse(row.stop);
        if (start<=at && stop>at) current.now=row;
        if (start>at && (!current.next || row.start<current.next.start)) current.next=row;
        if (!programmes.some(function (old) {return old.start<row.stop && old.stop>row.start;})) programmes=programmes.concat([row]);
      });
      view.nowNext[channel.id]=current;
      if (view.source && view.source.id===sourceId) {
        rememberGuideProgrammes([channel], programmes);
        if (view.screen==='catalog' && usesLiveGuide()) renderGuide(guideWindowChannels(), view.guideFrom, view.guideFrom+7200000);
      }
      renderNowNext(); refreshChannelRows();
    }).catch(function () {});
  }
  function previewChannel(channel) {
    cancelPreviewIdleTimer();
    var request = ++view.playbackRequest; view.channel = channel; view.item = null; view.sourceId = view.source.id; view.preview = true; view.player = false; updateLockButtons();
    var start = { request: request, sourceId: view.sourceId, channelId: channel.id, pending: true, ready: false }; previewStart = start;
    document.body.classList.add('preview-open'); nativeRect(previewRect()); text(byId('preview-title'), channel.name); text(byId('preview-status'), t("Loading stream…"));
    byId('preview-placeholder').hidden = true; text(byId('preview-hint'), t('OK — open fullscreen')); renderNowNext();
    refreshChannelRows();
    start.promise = query('playback.preview', { channel: channel, sourceId: view.sourceId, rect: previewRect() }).then(function () {
      if (request !== view.playbackRequest) return; start.ready = true; rememberReadyPlayer(channel, view.sourceId); updatePlayer(platform.getState()); refreshChannelRows();
      loadSelectedChannelGuide(channel, start.sourceId, request);
    }).catch(function (error) { if (request === view.playbackRequest) { text(byId('preview-status'), message(error, t("Could not start the preview."))); report(error); } }).then(function () { start.pending = false; syncPreviewIdleTimer(); });
    return start.promise;
  }
  function suspendPreview() {
    cancelPreviewIdleTimer();
    ++view.playbackRequest; previewStart = null; query('playback.stop').catch(report); view.preview = false; document.body.classList.remove('preview-open'); refreshChannelRows();
    showPreviewIdle();
  }
  function clearPlaybackPresentation() {
    cancelSeekIntent();
    ++timeshiftRequest; timeshiftRange = null; timeshiftFlight = null; timeshiftAt = 0;
    cancelPlayerZap();
    cancelPreviewIdleTimer();
    ++view.playbackRequest; previewStart = null; playerContent = null; view.player = false; view.playerReady = false; view.preview = false; view.channel = null; view.item = null;
    window.clearTimeout(hideTimer); hideTimer = null; document.body.classList.remove('player-open'); document.body.classList.remove('preview-open');
    byId('player-view').hidden = true; showPreviewIdle();
  }
  function showChrome(value) {
    if (!value && scrub) return;
    var previous = view.chrome; view.chrome = value; byId('player-chrome').hidden = !value; window.clearTimeout(hideTimer); hideTimer = null;
    if (value) hideSeekFeedback();
    if (value && !previous) focus(byId('play-pause'));
    if (value && view.playerReady) refreshTimeshiftRange();
    if (value && view.playerReady && view.playingState.playing && !view.playingState.buffering && !dialogs.length) hideTimer = window.setTimeout(function () { hideTimer = null; if (!scrub) showChrome(false); }, 5000);
  }
  function hideSeekFeedback() {
    window.clearTimeout(seekFeedbackTimer); seekFeedbackTimer = null;
    var node = byId('player-seek-feedback'); node.hidden = true; text(node, '');
  }
  function showSeekFeedback(target) {
    if (view.chrome) { hideSeekFeedback(); return; }
    var node = byId('player-seek-feedback'); text(node, t('Seeking to {position}', {position:time(target)})); node.hidden = false;
    window.clearTimeout(seekFeedbackTimer);
    seekFeedbackTimer = window.setTimeout(function () {
      seekFeedbackTimer = null;
      if (!seekHold) { node.hidden = true; text(node, ''); }
    }, 900);
  }
  function playContent(args) {
    cancelSeekIntent();
    ++timeshiftRequest; timeshiftRange = null; timeshiftFlight = null; timeshiftAt = 0;
    cancelPlayerZap();
    cancelPreviewIdleTimer();
    var sourceId = args.sourceId || view.source && view.source.id;
    if (!args.programme && args.channel && view.preview && previewStart && previewStart.pending && previewStart.sourceId === sourceId && previewStart.channelId === args.channel.id && previewStart.request === view.playbackRequest) {
      var preview = previewStart;
      if (!preview.fullscreen) preview.fullscreen = preview.promise.then(function () {
        if (preview.ready && preview.request === view.playbackRequest && view.preview && view.screen === 'catalog' && view.channel && view.channel.id === preview.channelId) return playContent(args);
      });
      return preview.fullscreen;
    }
    var content = args.item || args.channel, key = JSON.stringify([sourceId, content.kind || 'live', content.id, args.programme && args.programme.start, args.programme && args.programme.stop, args.resumeMode]);
    if (playerStart && playerStart.key === key && playerStart.request === view.playbackRequest) return playerStart.promise;
    var request = ++view.playbackRequest; if (!view.player) returnFocus = document.activeElement;
    episodeNavigation = null; completedEpisodeRequest = null;
    var parent = args.item && args.item.kind === 'episode' && view.episodes && view.episodes.sourceId === sourceId &&
      view.episodes.parent.id === args.item.parentId ? view.episodes.parent : null;
    if (!parent) view.episodes = null;
    var start = { key: key, request: request }; playerStart = start;
    playerContent = { args: Object.assign({}, args, { sourceId: sourceId }), profileId: view.profile && view.profile.id, request: request };
    view.channel = args.channel || null; view.item = args.item || null; view.sourceId = sourceId;
    renderEpisodeControls();
    view.player = true; view.playerReady = false; view.playerOrigin = view.screen; byId('player-view').hidden = false; byId('player-view').setAttribute('aria-busy', 'true');
    nativeRect(fullRect()); document.body.classList.add('player-open'); document.body.classList.remove('preview-open');
    text(byId('player-title'), args.channel ? args.channel.name : args.item.title); text(byId('player-status'), t("Loading stream…"));
    byId('player-favorite').hidden = !cap('favorites'); byId('player-settings').hidden = !(cap('tracks') || cap('rate') || cap('aspect') || cap('quality'));
    byId('player-episodes').hidden = !view.episodes || !args.item || args.item.kind !== 'episode'; renderNowNext(); showChrome(!args.keepChromeHidden); if (!args.keepChromeHidden) focus(byId('play-pause'));
    start.promise = query('playback.play', Object.assign({}, args, { sourceId: view.sourceId, rect: fullRect() })).then(function () {
      if (request !== view.playbackRequest) return;
      return afterLoadingPaint();
    }).then(function () {
      if (request !== view.playbackRequest) return;
      nativeRect(fullRect()); document.body.classList.add('player-open'); document.body.classList.remove('preview-open');
      return query('player.rect', { rect: fullRect() }).then(function () {
        if (request !== view.playbackRequest) return;
        nativeRect(fullRect()); document.body.classList.add('player-open'); document.body.classList.remove('preview-open');
        if (args.channel && !args.programme) {
          rememberReadyPlayer(args.channel, sourceId);
          loadSelectedChannelGuide(args.channel, sourceId, request);
        }
        view.playerReady = true; byId('player-view').setAttribute('aria-busy', 'false'); updatePlayer(platform.getState());
        if (args.item && args.item.kind === 'episode') {
          query('media.episodes', {item:args.item,parent:parent,sourceId:sourceId}).then(function (navigation) {
            if (request !== view.playbackRequest || !view.player || view.sourceId !== sourceId) return;
            episodeNavigation = navigation;
            if (navigation.parent) view.episodes = {parent:navigation.parent,sourceId:sourceId};
            renderEpisodeControls();
            if (view.playingState && view.playingState.completed) advanceCompletedEpisode(view.playingState);
          }).catch(function () { if (request === view.playbackRequest) renderEpisodeControls(); });
        }
      });
    }).catch(function (error) { if (request === view.playbackRequest) { byId('player-view').setAttribute('aria-busy', 'false'); text(byId('player-status'), message(error, t("Could not start playback."))); showChrome(true); } }).then(function () { if (playerStart === start) playerStart = null; });
    return start.promise;
  }
  function returnFromPlayer() {
    stopSeekHold();
    cancelPlayerZap();
    if (!view.playerReady) return stopPlayback(true);
    if (view.preview && view.channel && view.playerOrigin === 'catalog') {
      ++view.playbackRequest; view.player = false; view.playerReady = false; window.clearTimeout(hideTimer); document.body.classList.remove('player-open'); document.body.classList.add('preview-open');
      byId('player-view').hidden = true; nativeRect(previewRect()); query('player.rect', { rect: previewRect() }).catch(report); focus(visible(returnFocus) ? returnFocus : firstLiveChannel()); resetPreviewIdleTimer();
    } else stopPlayback(true);
  }
  function stopPlayback(restore) {
    cancelSeekIntent();
    cancelPlayerZap();
    cancelPreviewIdleTimer();
    var request = ++view.playbackRequest;
    return query('playback.stop').then(function () { if (request === view.playbackRequest) { clearPlaybackPresentation(); if (!restoreDetails() && restore) focus(returnFocus || byId('channel-search')); } }).catch(function (error) {
      if (request === view.playbackRequest) { text(byId('player-status'), message(error, t("Could not stop playback."))); report(error); }
    });
  }
  function control(action) { Promise.resolve().then(action).then(function () { updatePlayer(platform.getState()); }, function (error) { text(byId('player-status'), message(error, t("Could not perform this action."))); showChrome(true); }); }
  function playPause() {
    var state = platform.getState();
    // Backgrounding closes AVPlay while keeping the fullscreen selection.
    // Explicit Play must resolve it again through the normal source checks.
    if (view.player && state.nativeState === 'NONE' && playerContent && playerContent.request === view.playbackRequest &&
        playerContent.profileId === (view.profile && view.profile.id) && playerContent.args.sourceId === view.sourceId) {
      return playContent(playerContent.args);
    }
    return platform.playPause();
  }
  function cancelSeekIntent() {
    stopSeekHold();
    window.clearTimeout(seekTimer); seekTimer = null; seekIntent = null; scrub = null; hideSeekFeedback();
  }
  function seekBounds(state) {
    if (!state) return null;
    if (state.isLive) {
      var live = timeshiftRange, start = Number(live && live.start), end = Number(live && live.end);
      return isFinite(start) && isFinite(end) && start >= 0 && end > start ? {start:start,end:end,duration:end-start,live:true} : null;
    }
    var duration = Number(state.duration);
    return isFinite(duration) && duration > 0 ? {start:0,end:duration,duration:duration,live:false} : null;
  }
  function seekMaximum(bounds) { return bounds && bounds.live ? Math.max(bounds.start, bounds.end - Math.min(0.5, (bounds.end - bounds.start) / 2)) : bounds ? bounds.end : 0; }
  function seekDuration(state) { var bounds = seekBounds(state); return bounds ? bounds.duration : 0; }
  function refreshTimeshiftRange() {
    var args = playerContent && playerContent.args;
    var eligible = view.player && view.playerReady && view.playingState.isLive && args && args.channel && !args.item && !args.recordingId;
    if (!eligible || !view.chrome && !seekIntent && !scrub) {
      if (!eligible && timeshiftRange) { timeshiftRange = null; updatePlayerTimeline(view.playingState); }
      return Promise.resolve(null);
    }
    var now = Date.now();
    if (timeshiftFlight) return timeshiftFlight;
    if (now - timeshiftAt < 1000) return Promise.resolve(timeshiftRange);
    var request = ++timeshiftRequest, playback = view.playbackRequest;
    timeshiftAt = now;
    timeshiftFlight = query('player.timeshift.range').then(function (range) {
      if (request !== timeshiftRequest || playback !== view.playbackRequest || !view.player) return null;
      if (seekIntent || scrub) return timeshiftRange;
      var start = Number(range && range.start), end = Number(range && range.end);
      timeshiftRange = isFinite(start) && isFinite(end) && start >= 0 && end > start ? {start:start,end:end} : null;
      updatePlayerTimeline(view.playingState); updatePlayerHint(view.playingState);
      return timeshiftRange;
    }).catch(function () {
      if (request === timeshiftRequest && playback === view.playbackRequest && !seekIntent && !scrub) {
        timeshiftRange = null; updatePlayerTimeline(view.playingState);
      }
      return null;
    }).then(function (range) { if (request === timeshiftRequest) timeshiftFlight = null; return range; });
    return timeshiftFlight;
  }
  function goLive() {
    return refreshTimeshiftRange().then(function (range) {
      if (!range || !view.player || !view.playingState.isLive) return;
      seekIntent = {request:view.playbackRequest,target:seekMaximum({start:range.start,end:range.end,live:true})};
      window.clearTimeout(seekTimer); seekTimer = null; updatePlayerTimeline(view.playingState); flushSeekIntent();
    });
  }
  function setScrubTarget(target) {
    var state = platform.getState(), bounds = seekBounds(state), position = Number(target);
    if (!view.player || !bounds || !isFinite(position)) return false;
    scrub = {request:view.playbackRequest,target:Math.max(bounds.start,Math.min(seekMaximum(bounds),position))};
    showChrome(true); updatePlayerTimeline(state); return true;
  }
  function adjustScrub(delta) {
    var state = platform.getState(), bounds = seekBounds(state);
    if (!view.player || !bounds) return false;
    var position = scrub && scrub.request === view.playbackRequest ? scrub.target : Number(state.position);
    if (!isFinite(position)) position = bounds.start;
    return setScrubTarget(position + delta);
  }
  function cancelScrub() {
    scrub = null;
    if (view.player) updatePlayerTimeline(platform.getState());
  }
  function commitScrub() {
    if (!scrub) return false;
    var pending = scrub, state = platform.getState(), bounds = seekBounds(state);
    scrub = null;
    if (pending.request !== view.playbackRequest || !view.player || !bounds) {
      updatePlayerTimeline(state); return false;
    }
    seekIntent = {request:view.playbackRequest,target:Math.max(bounds.start,Math.min(seekMaximum(bounds),pending.target))};
    window.clearTimeout(seekTimer); seekTimer = null;
    updatePlayerTimeline(state); flushSeekIntent(); return true;
  }
  function seekBarClick(event) {
    var track = byId('player-progress-track'), trackBounds = track.getBoundingClientRect(), range = seekBounds(platform.getState());
    if (!view.player || !range || !(trackBounds.width > 0) || !isFinite(Number(event.clientX))) return;
    if (event.detail === 0 && !Number(event.clientX) && !Number(event.clientY)) return;
    if (event.preventDefault) event.preventDefault();
    focus(track);
    setScrubTarget(range.start + (Number(event.clientX) - trackBounds.left) * range.duration / trackBounds.width);
    commitScrub();
  }
  function stopSeekHold() {
    if (seekHold) window.clearTimeout(seekHold.timer);
    seekHold = null;
  }
  function startSeekHold(key, delta) {
    if (seekHold && seekHold.key === key) return;
    stopSeekHold();
    var state = platform.getState();
    if (!seekDuration(state)) { seek(delta); return; }
    var hold = {key:key, request:view.playbackRequest, timer:null}; seekHold = hold;
    function step() {
      if (seekHold !== hold) return;
      if (!view.player || dialogs.length || hold.request !== view.playbackRequest) { stopSeekHold(); return; }
      seek(delta);
      hold.timer = window.setTimeout(step, 300);
    }
    seek(delta);
    hold.timer = window.setTimeout(step, 400);
  }
  function onKeyUp(event) {
    var key = event.keyCode || event.which;
    if (window.TVBroPlatformAdapters && typeof window.TVBroPlatformAdapters.normalizeKey === 'function') key = window.TVBroPlatformAdapters.normalizeKey(key);
    if (seekHold && seekHold.key === key) stopSeekHold();
  }
  function flushSeekIntent() {
    seekTimer = null;
    if (seekFlight || !seekIntent) return;
    var intent = seekIntent, target = intent.target;
    if (intent.request !== view.playbackRequest || !view.player) { cancelSeekIntent(); return; }
    seekFlight = platform.seek(target);
    seekFlight.then(function () {
      if (seekIntent !== intent || intent.request !== view.playbackRequest) return;
      if (intent.target === target) seekIntent = null;
      updatePlayer(platform.getState());
    }, function (error) {
      if (seekIntent !== intent || intent.request !== view.playbackRequest) return;
      stopSeekHold();
      seekIntent = null; text(byId('player-status'), message(error, t('Could not perform this action.'))); showChrome(true);
    }).then(function () {
      seekFlight = null;
      if (seekIntent && seekIntent.request === view.playbackRequest) flushSeekIntent();
    });
  }
  function seek(delta) {
    var state = platform.getState(), bounds = seekBounds(state); if (!bounds) { showChrome(true); return; }
    if (view.chrome) showChrome(true);
    if (!seekIntent || seekIntent.request !== view.playbackRequest) seekIntent = {request:view.playbackRequest,target:isFinite(Number(state.position)) ? Number(state.position) : bounds.start};
    seekIntent.target = Math.max(bounds.start, Math.min(seekMaximum(bounds), seekIntent.target + delta));
    showSeekFeedback(seekIntent.target); updatePlayerTimeline(state);
    window.clearTimeout(seekTimer);
    seekTimer = window.setTimeout(flushSeekIntent, 120);
  }
  function playerChannels() {
    return view.channel && view.playingState.isLive && view.source && view.source.id === view.sourceId ? view.channels : [];
  }
  function rememberReadyPlayer(channel, sourceId) {
    var profileId = view.profile && view.profile.id;
    if (readyPlayer && readyPlayer.sourceId === sourceId && readyPlayer.profileId === profileId) {
      if (String(readyPlayer.channel.id) !== String(channel.id)) previousPlayer = readyPlayer;
    } else previousPlayer = null;
    readyPlayer = { channel: channel, sourceId: sourceId, profileId: profileId };
  }
  function channelIndex(channels, channel) {
    for (var i = 0; i < channels.length; i++) if (channel && String(channels[i].id) === String(channel.id)) return i;
    return -1;
  }
  function showPlayerZap(label) {
    window.clearTimeout(playerZapFeedbackTimer); playerZapFeedbackTimer = null;
    text(byId('player-zap-status'), label); byId('player-zap-status').hidden = !label;
  }
  function cancelPlayerZap() {
    window.clearTimeout(playerZapTimer); playerZapTimer = null;
    playerZapPending = null; playerZapDigits = ''; showPlayerZap('');
  }
  function commitZap() {
    var channels = playerChannels(), channel = playerZapPending, digits = playerZapDigits;
    if (digits) channel = channels[Number(digits) - 1];
    var keepChromeHidden = !view.chrome, sourceId = view.sourceId;
    cancelPlayerZap();
    if (channel && channelIndex(channels, channel) >= 0) {
      var panel = dialogs[dialogs.length - 1];
      if (panel && panel.followsPlayback && digits) panel.showChannel(channel);
      playContent({ channel: channel, sourceId: sourceId, keepChromeHidden: keepChromeHidden });
    }
    else if (digits) {
      showPlayerZap(t('No channel {number}', { number: digits }));
      playerZapFeedbackTimer = window.setTimeout(function () { showPlayerZap(''); }, 1500);
    }
  }
  function zap(delta) {
    var all = playerChannels(); if (!all.length) return;
    var current = playerZapPending || view.channel, channels = view.filtered.length ? view.filtered : all;
    var index = channelIndex(channels, current);
    if (index < 0) { channels = all; index = channelIndex(channels, current); }
    if (index < 0 || channels.length < 2) return;
    playerZapDigits = ''; playerZapPending = channels[(index + delta + channels.length) % channels.length];
    var panel = dialogs[dialogs.length - 1];
    if (panel && panel.followsPlayback) panel.showChannel(playerZapPending);
    else showPlayerZap((channelIndex(all, playerZapPending) + 1) + ' · ' + playerZapPending.name);
    var directSource = view.source.kind === 'm3u' || view.source.kind === 'xtream';
    window.clearTimeout(playerZapTimer); playerZapTimer = window.setTimeout(commitZap, directSource ? 350 : 600);
  }
  function zapDigit(digit) {
    var channels = playerChannels(); if (!channels.length) return;
    if (playerZapDigits.length >= String(channels.length).length) playerZapDigits = '';
    playerZapDigits += String(digit); playerZapPending = null;
    var channel = channels[Number(playerZapDigits) - 1];
    showPlayerZap(playerZapDigits + (channel ? ' · ' + channel.name : ''));
    window.clearTimeout(playerZapTimer); playerZapTimer = window.setTimeout(commitZap, 1200);
  }
  function previousPlayerChannel() {
    var channels = playerChannels(), previous = previousPlayer;
    cancelPlayerZap();
    if (!previous || previous.sourceId !== view.sourceId || previous.profileId !== (view.profile && view.profile.id) || channelIndex(channels, previous.channel) < 0) return;
    var panel = dialogs[dialogs.length - 1];
    if (panel && panel.followsPlayback) panel.showChannel(previous.channel);
    playContent({ channel: previous.channel, sourceId: view.sourceId, keepChromeHidden: !view.chrome });
  }
  function openPlayerChannels(followPlayback, offset) {
    var all = playerChannels(); if (!all.length) return;
    cancelPlayerZap();
    var channels = view.filtered.length && channelIndex(view.filtered, view.channel) >= 0 ? view.filtered : all;
    var selected = Math.max(0, channelIndex(channels, view.channel)), first = Math.max(0, selected - 10);
    var record = dialog(t('Channel list')); record.playerChannels = true;
    record.followsPlayback = followPlayback === true;
    var list = element('div', record.followsPlayback ? 'player-channel-overlay-list' : 'dialog-list'); record.body.appendChild(list);
    if (record.followsPlayback) {
      record.node.className += ' player-channel-overlay';
      record.node.firstChild.hidden = record.error.hidden = record.actions.hidden = true;
    }
    document.body.classList.add('player-channel-panel');
    function tune(channel) {
      closeDialog(false, record);
      if (!record.followsPlayback || !view.playerReady || !view.channel || String(view.channel.id) !== String(channel.id)) {
        playContent({ channel: channel, sourceId: view.sourceId, keepChromeHidden: true });
      }
    }
    function render() {
      clear(list); clear(record.actions);
      var follows = record.followsPlayback, start = follows ? selected - 2 : first;
      var end = follows ? selected + 3 : Math.min(channels.length, first + 21), current = null;
      for (var i = start; i < end; i++) (function (index) {
        var channel = channels[index], active = index === selected;
        if (!channel) {
          var slot = element('div', 'player-channel-overlay-slot');
          slot.setAttribute('aria-hidden', 'true'); list.appendChild(slot); return;
        }
        var row = button(follows ? null : (channelIndex(all, channel) + 1) + ' · ' + channel.name,
          (follows ? 'player-channel-overlay-slot' : 'button') + (active ? ' selected-option' : ''), function () {
          tune(channel);
        });
        var guide = view.nowNext[channel.id];
        if (follows) {
          if (!active) {
            row.setAttribute('tabindex', '-1');
            row.removeAttribute('data-nav');
          }
          var nowTitle = active && guide && guide.now && typeof guide.now.title === 'string' && guide.now.title.trim();
          row.appendChild(element('span', nowTitle ? 'player-channel-station' : active ? 'player-channel-current' : '', channel.name));
          if (nowTitle) row.appendChild(element('span', 'player-channel-current', nowTitle));
          var next = active && guide && guide.next;
          if (next && typeof next.title === 'string' && Date.parse(next.start) > Date.now()) {
            var nextTitle = next.title.trim();
            if (nextTitle) row.appendChild(element('span', 'player-channel-upcoming', t('Next') + ' ' + clock(next.start) + ' · ' + nextTitle));
          }
        } else if (guide && guide.now) {
          row.appendChild(element('span', 'player-channel-programme', guide.now.title));
        }
        row.id = 'player-channel-' + index; list.appendChild(row); if (active) current = row;
      }(i));
      if (!follows) {
        if (first > 0) dialogButton(record, t('Previous channels'), function () { first = Math.max(0, first - 21); render(); });
        if (end < channels.length) dialogButton(record, t('Next channels'), function () { first = end; render(); });
        dialogButton(record, t('Back'), function () { closeDialog(true); });
      }
      focus(current || list.firstChild);
    }
    record.showChannel = function (channel) {
      selected = Math.max(0, channelIndex(channels, channel)); first = Math.max(0, selected - 10); render();
    };
    record.moveSelection = function (delta) {
      var index = Math.max(0, Math.min(channels.length - 1, selected + delta));
      if (index !== selected) { selected = index; render(); }
    };
    record.activateSelected = function () { tune(channels[selected]); };
    record.renderChannels = render;
    if (offset) selected = Math.max(0, Math.min(channels.length - 1, selected + offset));
    render();
  }
  function updatePlayerTimeline(state) {
    state = state || {};
    text(byId('player-clock'), clock(Date.now()));
    var bounds = seekBounds(state), duration = bounds ? bounds.duration : 0, position = Number(state.position);
    if (!isFinite(position)) position = bounds ? bounds.start : 0;
    if (bounds) position = Math.max(bounds.start, Math.min(seekMaximum(bounds), position));
    if (!duration || scrub && scrub.request !== view.playbackRequest) scrub = null;
    if (bounds && scrub && scrub.request === view.playbackRequest) position = Math.max(bounds.start, Math.min(seekMaximum(bounds), scrub.target));
    else if (bounds && seekIntent && seekIntent.request === view.playbackRequest) position = Math.max(bounds.start, Math.min(seekMaximum(bounds), seekIntent.target));
    var progress = byId('player-progress'), track = byId('player-progress-track'); progress.hidden = !duration;
    track.disabled = !duration; track.tabIndex = duration ? 0 : -1;
    track.setAttribute('aria-disabled', duration ? 'false' : 'true');
    track.setAttribute('aria-valuemin', String(bounds ? bounds.start : 0)); track.setAttribute('aria-valuemax', String(bounds ? bounds.end : 0));
    var liveBehind = bounds && bounds.live ? Math.max(0, bounds.end - position) : 0;
    var label = bounds && bounds.live ? liveBehind <= 1 ? t('LIVE') : t('{position} behind live', {position:time(liveBehind)}) : duration ? time(position) + ' / ' + time(bounds.end) : '';
    track.setAttribute('aria-valuenow', String(position)); track.setAttribute('aria-valuetext', label);
    byId('player-progress-fill').style.width = (duration && bounds ? (position - bounds.start) * 100 / duration : 0) + '%';
    text(byId('player-time'), label);
    byId('player-live-edge').hidden = !(bounds && bounds.live);
    byId('player-go-live').hidden = !(bounds && bounds.live && liveBehind > 2);
    byId('player-channels').hidden = !state.isLive || !playerChannels().length;
    byId('player-previous').hidden = !state.isLive || !playerChannels().length;
    byId('player-previous').disabled = !previousPlayer || previousPlayer.sourceId !== view.sourceId || previousPlayer.profileId !== (view.profile && view.profile.id) || channelIndex(playerChannels(), previousPlayer.channel) < 0;
    byId('player-audio').hidden = !cap('tracks'); byId('player-subtitles').hidden = !cap('tracks');
    var args = playerContent && playerContent.args;
    byId('player-record').hidden = view.recordingActive || !cap('recording') || !state.isLive || !view.channel || !args || !args.channel || !!args.recordingId;
  }
  function updatePlayerHint(state) {
    var onSlider = scrub || document.activeElement === byId('player-progress-track');
    text(byId('player-hint'), onSlider ? t('← / → — adjust · OK — seek · Back — cancel') : view.chrome ?
      t('Arrows — choose controls · OK — activate · Back — hide controls') : state.isLive ?
        t('↑ / ↓ — browse channels · ← — channel list · → — previous channel · OK — show controls · Back — return to TV') :
        t('← / → — seek · ↑ / ↓ — controls · OK — controls · Back — return to TV'));
  }
  function time(seconds) { var n = Math.max(0, Math.floor(Number(seconds) || 0)), m = Math.floor(n / 60); return m + ':' + (n % 60 < 10 ? '0' : '') + (n % 60); }
  function clock(value) { var d = new Date(value); return isNaN(d.getTime()) ? '' : ('0' + d.getHours()).slice(-2) + ':' + ('0' + d.getMinutes()).slice(-2); }
  function updatePlayer(state) {
    if (state && typeof state.recordingActive === 'boolean' && view.recordingActive !== state.recordingActive) {
      view.recordingActive = state.recordingActive; updateRecordingControls();
      if (view.screen === 'recordings') loadRecordings();
    }
    if (state && typeof state.catalogRevision === 'number' && state.catalogRevision !== view.catalogRevision) {
      var changedCatalog = view.catalogRevision != null; view.catalogRevision = state.catalogRevision;
      if (changedCatalog) refreshLibraryPresentation(true);
    }
    if (state && typeof state.guideRevision === 'number' && state.guideRevision !== view.guideRevision) {
      view.guideRevision = state.guideRevision;
      if (state.guideRevision > 0 && view.screen === 'catalog') {
        view.nowNextAt = Object.create(null);
        if (usesLiveGuide()) fetchGuide(true);
        else loadNowNext(view.filtered.slice(view.page * livePageSize, (view.page + 1) * livePageSize));
      }
    }
    if (state && typeof state.libraryRevision === 'number' && state.libraryRevision !== view.libraryRevision) {
      var changedLibrary = view.libraryRevision != null; view.libraryRevision = state.libraryRevision;
      if (changedLibrary) refreshLibraryPresentation();
    }
    var stages = { 'profile-prepare': 'Preparing your profile…', 'profile-download': 'Downloading your profile…',
      'profile-save': 'Saving your profile…', 'source-connect': 'Connecting to source…',
      'source-channels': 'Loading channels and categories…', 'guide-download': 'Loading guide…',
      'catalog-read': 'Reading saved channel list…', 'catalog-save': 'Saving channel list…',
      'catalog-live': 'Preparing live TV…', 'catalog-movie': 'Preparing movies…',
      'catalog-series': 'Preparing series…', 'catalog-guide': 'Loading guide…', 'catalog-persist': 'Saving your library…' };
    if (view.setupLoad && view.busy && state) view.setupLoad.importProgress = state.importProgress;
    if (state && (view.busy || view.pairingDownloading) && typeof state.loadingStage === 'string' && Object.prototype.hasOwnProperty.call(stages, state.loadingStage)) {
      var progress = t(stages[state.loadingStage]);
      if (view.screen === 'pairing' && view.pairingDownloading) { view.pairingStage = progress; text(byId('pairing-status'), progress); }
      status(progress, false, true);
      view.statusStage = state.loadingStage;
    } else if (state && state.loadingStage === null && view.statusStage === 'guide-download') {
      status('');
    }
    var warnings = state && state.catalogPreparation && state.catalogPreparation.warnings || [];
    if (view.setupLoad && view.busy && state) renderSetupProgress(state.catalogPreparation);
    var warningKey = warnings.length ? JSON.stringify(warnings) : '';
    if (!view.busy && !view.player && warningKey && view.catalogPreparationWarningKey !== warningKey) {
      view.catalogPreparationWarningKey = warningKey;
      status(t('Some sections could not be loaded: {sections}. Available sections remain usable.', {
        sections:warnings.map(function (warning) { return warning.label && t(warning.label); }).filter(Boolean).join(', ')}));
    } else if (!warningKey) view.catalogPreparationWarningKey = '';
    var previousState = view.playingState || {};
    state = state || {}; view.playingState = state; text(byId('play-pause'), state.playing ? t("Pause") : t("Play"));
    if (view.player && state.isLive && view.chrome) refreshTimeshiftRange();
    var duration = seekDuration(state);
    byId('seek-back').hidden = !!state.isLive; byId('seek-forward').hidden = !!state.isLive;
    byId('seek-back').disabled = !duration; byId('seek-forward').disabled = !duration; byId('player-live-badge').hidden = !state.isLive;
    updatePlayerHint(state);
    updatePlayerTimeline(state);
    var label = state.error ? message(state.error, t("Playback failed.")) : state.buffering ? t("Buffering…") : state.isLive ? t("Live") : duration ? time(state.position) + ' / ' + time(duration) : state.playing ? t("Live") : t("Paused");
    if (view.playerReady) text(byId('player-status'), label); text(byId('preview-status'), label);
    // Loading and rebuffering must preserve the viewer's choice: hidden live
    // controls keep the arrows available for the next channel change.
    var needsControls = !state.playing && (state.error || view.playerReady && (state.nativeState === 'PAUSED' || !state.isLive && !state.buffering));
    var changedStatus = previousState.playing || previousState.buffering || previousState.nativeState !== state.nativeState ||
      !!previousState.error !== !!state.error || previousState.error && state.error && previousState.error.message !== state.error.message;
    if (view.player && needsControls && changedStatus) showChrome(true); else if (view.player && view.chrome && !hideTimer) showChrome(true);
    syncPreviewIdleTimer();
    advanceCompletedEpisode(state);
  }
  function refreshLibraryPresentation(catalogOnly) {
    if (!view.profile) return;
    var request = view.request, profileId = view.profile.id, sourceId = view.source && view.source.id;
    var favoritesOpen = view.screen === 'media' && view.mediaKind === 'favorites';
    Promise.all([query('sources.catalog'),query('sources.list'), favoritesOpen
      ? query('favorites.list', {silent:true}) : null]).then(function (data) {
      if (request !== view.request || !view.profile || view.profile.id !== profileId || sourceId !== (view.source && view.source.id)) return;
      view.sources = array(data[1]); if (favoritesOpen) view.favorites = array(data[2]);
      var catalog = data[0];
      if (catalog && catalog.source && catalog.source.id === sourceId) {
        if (JSON.stringify(view.source) !== JSON.stringify(catalog.source)) view.source = catalog.source;
        view.channels = array(catalog.channels); view.categories = array(catalog.categories);
        if (catalog.capabilities) view.caps = catalog.capabilities;
        if (view.category !== null && !view.categories.some(function (category) {return category.id === view.category;})) view.category = null;
        if (!view.player && view.screen === 'catalog') {
          var retained = document.activeElement, attribute = retained && retained.classList && retained.classList.contains('channel-row') ? 'data-channel-id' : 'data-category-id';
          var retainedId = retained && retained.getAttribute && retained.getAttribute(attribute);
          var list = byId('channel-list'), scroll = list.scrollTop;
          renderCategories(); renderChannels(true);
          if (retainedId && !dialogs.length && document.activeElement !== retained) {
            var rows = document.querySelectorAll('[' + attribute + ']');
            for (var i = 0; i < rows.length; i++) if (rows[i].getAttribute(attribute) === retainedId && visible(rows[i])) { focus(rows[i]); break; }
          }
          list.scrollTop = scroll;
        }
        text(byId('home-source'),sourceName(view.source));
      }
      if (!catalogOnly && !view.player && !dialogs.length && view.screen === 'media') {
        if (view.mediaKind === 'favorites') renderFavoriteItems();
        else {
          var kind = view.mediaKind;
          query('catalog.categories',{kind:kind}).then(function (categories) {
            if (request !== view.request || view.screen !== 'media' || view.mediaKind !== kind || view.player || dialogs.length) return;
            view.mediaCategories = array(categories);
            if (view.mediaCategory !== null && !view.mediaCategories.some(function (category) {return category.id === view.mediaCategory;})) view.mediaCategory = null;
            renderMediaCategories(); if (kind === 'series') {seriesList = null;view.mediaPage = 1;view.mediaSlice = 0;} fetchMedia();
          }).catch(report);
        }
      }
      if (view.screen === 'sources') renderSources();
      dialogs.forEach(function (record) { if (record.mediaDetails) updateSeriesProgress(record); });
    }).catch(report);
  }
  function renderEpisodeControls() {
    var enabled = view.item && view.item.kind === 'episode';
    byId('previous-episode').hidden = byId('next-episode').hidden = !enabled;
    byId('previous-episode').disabled = !episodeNavigation || !episodeNavigation.previous;
    byId('next-episode').disabled = !episodeNavigation || !episodeNavigation.next;
    byId('player-episodes').hidden = !enabled || !view.episodes;
  }
  function changeEpisode(delta) {
    var item = episodeNavigation && (delta < 0 ? episodeNavigation.previous : episodeNavigation.next);
    if (!item || !view.player) return;
    playContent({item:item,sourceId:view.sourceId,resumeMode:'beginning'});
  }
  function advanceCompletedEpisode(state) {
    if (!view.player || !view.playerReady || !state.completed || state.error || !view.item || view.item.kind !== 'episode' ||
        !state.currentItem || state.currentItem.id !== view.item.id || !episodeNavigation || completedEpisodeRequest === view.playbackRequest) return;
    completedEpisodeRequest = view.playbackRequest;
    if (episodeNavigation.next) changeEpisode(1);
  }
  function contentArgs(entry) {
    if (entry.channel || entry.item) return { channel: entry.channel || undefined, item: entry.item || undefined, sourceId: entry.sourceId };
    return entry.kind && entry.kind !== 'live' ? { item: entry, sourceId: entry.sourceId || view.source && view.source.id } : { channel: entry, sourceId: entry.sourceId || view.source && view.source.id };
  }
  function renderHistory(parent, entries) {
    if (parent === byId('home-history-list')) { view.history = array(entries); renderHomeHistory(); return; }
    clear(parent); entries.slice(0, homeHistoryPageSize).forEach(function (entry) { parent.appendChild(mediaCard(entry)); });
  }
  function renderHomeHistory() {
    var list = byId('home-history-list'), entries = array(view.history), active = document.activeElement;
    var retainedIndex = list.contains(active) && active.getAttribute('data-history-index') !== null ? Number(active.getAttribute('data-history-index')) : -1;
    var pages = Math.max(1, Math.ceil(entries.length / homeHistoryPageSize));
    view.historyPage = Math.max(0, Math.min(Number(view.historyPage) || 0, pages - 1));
    var start = view.historyPage * homeHistoryPageSize, end = Math.min(start + homeHistoryPageSize, entries.length);
    clear(list);
    for (var index = start; index < end; index++) {
      var card = mediaCard(entries[index]); card.id = 'home-history-row-' + index; card.setAttribute('data-history-index', String(index)); list.appendChild(card);
    }
    var controls = byId('home-history-controls');
    controls.hidden = entries.length <= homeHistoryPageSize;
    byId('home-history-previous').disabled = view.historyPage <= 0;
    byId('home-history-next').disabled = view.historyPage + 1 >= pages;
    text(byId('home-history-page'), (view.historyPage + 1) + ' / ' + pages);
    if (retainedIndex >= start && retainedIndex < end) focus(byId('home-history-row-' + retainedIndex));
  }
  function pageHistory(delta) {
    var pages = Math.max(1, Math.ceil(array(view.history).length / homeHistoryPageSize));
    var next = Math.max(0, Math.min(pages - 1, (Number(view.historyPage) || 0) + delta));
    if (next === view.historyPage) return;
    view.historyPage = next; renderHomeHistory();
    focus(byId('home-history-row-' + (next * homeHistoryPageSize)) || (delta < 0 ? byId('home-history-previous') : byId('home-history-next')));
  }
  function moveHomeHistory(key, active) {
    if (dialogs.length || view.player || view.screen !== 'home' || key !== 37 && key !== 39) return false;
    var value = active && active.getAttribute && active.getAttribute('data-history-index');
    if (value === null || value === undefined) return false;
    var index = Number(value), next = index + (key === 37 ? -1 : 1);
    if (!isFinite(index) || next < 0 || next >= array(view.history).length) return false;
    var nextPage = Math.floor(next / homeHistoryPageSize);
    if (nextPage !== view.historyPage) { view.historyPage = nextPage; renderHomeHistory(); }
    focus(byId('home-history-row-' + next)); return true;
  }
  function showRecordings() {
    if (!cap('recording')) return;
    view.recordingReturnFocus = document.activeElement;
    showScreen('recordings'); focus(byId('recordings-refresh'));
    return loadRecordings().then(function () {
      if (view.screen !== 'recordings') return;
      focus(byId('recordings-list').querySelector('button') || byId('recordings-schedules').querySelector('button') || byId('recordings-refresh'));
    });
  }
  function recordingBytes(value) {
    var bytes = Number(value); if (!isFinite(bytes) || bytes < 0) return '';
    var units = ['B','KB','MB','GB','TB'], unit = 0;
    while (bytes >= 1024 && unit < units.length - 1) { bytes /= 1024; unit++; }
    var amount = unit ? Number(bytes.toFixed(1)) : Math.round(bytes);
    return amount + ' ' + units[unit];
  }
  function recordingTime(value) {
    var date = new Date(value); return isNaN(date.getTime()) ? '' : date.toLocaleString(uiLanguage);
  }
  function recordingStatus(value) {
    var labels = {recording:'Recording',scheduled:'Scheduled',complete:'Saved',saved:'Saved',failed:'Failed',interrupted:'Interrupted',missed:'Missed',conflict:'Conflict',cancelled:'Cancelled'};
    return t(labels[value] || 'Saved');
  }
  function renderRecordings() {
    var recordings = array(view.recordings), schedules = array(view.schedules), list = byId('recordings-list'), planned = byId('recordings-schedules');
    clear(list); clear(planned);
    recordings.forEach(function (recording) {
      var row = element('div', 'recording-row');
      var play = button(recording.title || t('Recording'), 'button recording-row-title', function () { playRecording(recording); });
      play.disabled = recording.status === 'recording' || Number(recording.bytes) === 0;
      row.appendChild(play);
      row.appendChild(element('span', 'recording-row-meta', recordingStatus(recording.status)));
      if (recording.bytes != null) row.appendChild(element('span', 'recording-row-meta', recordingBytes(recording.bytes)));
      if (recording.startedAt) row.appendChild(element('span', 'recording-row-meta', recordingTime(recording.startedAt)));
      if (recording.status === 'recording') row.appendChild(button(t('Stop'), 'button', function () { stopRecording(recording.id); }));
      else row.appendChild(button(t('Remove'), 'button', function () { removeRecording(recording); }));
      list.appendChild(row);
    });
    schedules.forEach(function (schedule) {
      var row = element('div', 'recording-row');
      row.appendChild(element('span', 'recording-row-title', schedule.title || t('Scheduled')));
      row.appendChild(element('span', 'recording-row-meta', recordingStatus(schedule.status)));
      if (schedule.startAt) row.appendChild(element('span', 'recording-row-meta', recordingTime(schedule.startAt)));
      if (schedule.repeat && schedule.repeat.length) row.appendChild(element('span', 'recording-row-meta', t('Weekly')));
      row.appendChild(button(t('Cancel schedule'), 'button', function () { cancelScheduledRecording(schedule.id); }));
      planned.appendChild(row);
    });
    var quota = view.recordingQuota, used = quota && Number(quota.usedBytes), limit = quota && Number(quota.limitBytes);
    text(byId('recordings-quota'), quota && isFinite(used) && isFinite(limit) ? t('Storage used: {used} / {limit}', {used:recordingBytes(used),limit:recordingBytes(limit)}) : '');
    byId('recordings-empty').hidden = !!(recordings.length || schedules.length);
  }
  function loadRecordings() {
    var request = ++view.recordingRequest, screen = view.screen;
    text(byId('recordings-status'), t('Loading recordings…')); byId('recordings-retry').hidden = true;
    return query('dvr.list').then(function (data) {
      if (request !== view.recordingRequest || screen !== view.screen) return;
      view.recordings = array(data && data.recordings); view.schedules = array(data && data.schedules); view.recordingQuota = data && data.quota || null;
      view.recordingActive = view.recordings.some(function (row) { return row.status === 'recording'; }); updateRecordingControls();
      renderRecordings(); text(byId('recordings-status'), '');
    }).catch(function (error) {
      if (request === view.recordingRequest && screen === view.screen) {
        text(byId('recordings-status'), message(error, t('Could not load recordings.'))); byId('recordings-retry').hidden = false;
      }
    });
  }
  function playRecording(recording) {
    return playContent({item:{id:recording.id,title:recording.title,kind:'movie'},sourceId:view.source && view.source.id,recordingId:recording.id});
  }
  function startRecording(channel, title, record) {
    if (!cap('recording') || !channel || !view.source) return Promise.resolve();
    if (view.recordingActive) return Promise.resolve();
    return query('dvr.start', {sourceId:view.source.id,channelId:channel.id,title:title || channel.title || channel.name}).then(function (data) {
      view.recordingActive = !!(data && data.status === 'recording'); updateRecordingControls(); updatePlayerTimeline(view.playingState);
      status(t('Recording started.'));
      if (record && !record.closed) closeDialog(false, record);
      if (view.screen === 'recordings') return loadRecordings();
      return data;
    }).catch(function (error) {
      if (record && !record.closed) text(record.error, message(error, t('Could not start recording.')));
      else report(error, t('Could not start recording.'));
    });
  }
  function scheduleProgramme(channel, programme, repeat, record) {
    if (!cap('recording') || !channel || !programme || !view.source) return Promise.resolve();
    var startAt = new Date(programme.start), endAt = new Date(programme.stop);
    if (isNaN(startAt.getTime()) || isNaN(endAt.getTime()) || endAt <= startAt) {
      if (record) text(record.error, t('Could not schedule recording.'));
      else status(t('Could not schedule recording.'), true);
      return Promise.resolve();
    }
    var args = {sourceId:view.source.id,channelId:channel.id,title:programme.title,startAt:startAt.getTime(),endAt:endAt.getTime()};
    if (repeat) args.repeat = [startAt.getDay()];
    return query('dvr.schedule', args).then(function (data) {
      status(t(repeat ? 'Weekly recording scheduled.' : 'Recording scheduled.'));
      if (record && !record.closed) closeDialog(false, record);
      if (view.screen === 'recordings') return loadRecordings();
      return data;
    }).catch(function (error) {
      if (record && !record.closed) text(record.error, message(error, t('Could not schedule recording.')));
      else report(error, t('Could not schedule recording.'));
    });
  }
  function stopRecording(id) {
    return query('dvr.stop', {id:id}).then(function (data) {
      view.recordingActive = false; updateRecordingControls(); updatePlayerTimeline(view.playingState);
      status(t('Recording stopped.'));
      if (view.screen === 'recordings') return loadRecordings();
      return data;
    }).catch(function (error) { report(error, t('Could not stop recording.')); });
  }
  function cancelScheduledRecording(id) {
    return query('dvr.cancel', {id:id}).then(function (data) {
      status(t('Schedule cancelled.'));
      if (view.screen === 'recordings') return loadRecordings();
      return data;
    }).catch(function (error) { report(error, t('Could not cancel the schedule.')); });
  }
  function removeRecording(recording) { return confirmRecordingRemoval(recording); }
  function confirmRecordingRemoval(recording) {
    var record = dialog(t('Delete recording?'));
    record.body.appendChild(element('p', 'muted', recording.title || t('Recording')));
    dialogButton(record, t('Delete recording'), function () {
      query('dvr.remove', {id:recording.id}).then(function () {
        closeDialog(false, record); status(t('Recording removed.'));
        if (view.screen === 'recordings') return loadRecordings();
      }).catch(function (error) { if (!record.closed) text(record.error, message(error, t('Could not remove recording.'))); });
    }, true);
    dialogButton(record, t('Cancel'), function () { closeDialog(true, record); });
    focus(record.actions.firstChild); return record;
  }
  function mediaCard(entry) {
    var args = contentArgs(entry), item = args.item || args.channel, node = button('', 'media-card', function () { openEntry(entry); });
    renderMediaCard(node, item);
    return node;
  }
  function renderMediaCard(node, item) {
    clear(node);
    if (item.poster || item.logo) image(item.poster || item.logo, 'media-poster', node); else node.appendChild(element('span', 'poster-placeholder', item.kind && item.kind !== 'live' ? '▶' : 'TV'));
    node.appendChild(element('span', 'media-card-title', item.title || item.name));
    if (item.year || item.rating) node.appendChild(element('span', 'media-card-meta', [item.year, item.rating].filter(function (value) { return value != null && value !== ''; }).join(' · ')));
  }
  function resetMediaMetadata(request, source, profile) {
    mediaMetadataRequest = request; mediaMetadataSource = source; mediaMetadataProfile = profile;
    mediaMetadata = Object.create(null); mediaMetadataOrder = []; mediaEnrichmentQueue = []; mediaEnrichmentBlocked = false;
  }
  function rememberMediaMetadata(key, state, failed) {
    if (mediaMetadata[key] !== state) return;
    state.status = failed ? 'failed' : 'done'; state.card = null; state.item = null;
    mediaMetadata[key] = failed ? state : true;
    var previous = mediaMetadataOrder.indexOf(key); if (previous >= 0) mediaMetadataOrder.splice(previous, 1);
    mediaMetadataOrder.push(key);
    while (mediaMetadataOrder.length > 128) {
      var expired = mediaMetadataOrder.shift(), entry = mediaMetadata[expired];
      if (entry === true || entry && entry.status === 'failed') delete mediaMetadata[expired];
    }
  }
  function pumpMediaEnrichment() {
    if (view.screen !== 'media' || !view.source) { resetMediaMetadata(null, null, null); return; }
    if (mediaMetadataRequest !== view.mediaRequest || mediaMetadataSource !== view.source || mediaMetadataProfile !== view.profile) {
      resetMediaMetadata(view.mediaRequest, view.source, view.profile);
    }
    if (mediaEnrichmentActive || mediaEnrichmentBlocked || dialogs.length || detailsStart || !mediaEnrichmentQueue.length) return;
    var request = mediaMetadataRequest, source = mediaMetadataSource, profile = mediaMetadataProfile;
    var batch = mediaEnrichmentQueue.splice(0, 4), layout = seriesList && seriesList.layout;
    var firstChanged = layout ? layout.count : 0;
    batch.forEach(function (state) { state.status = 'active'; state.item = state.card.item; });
    mediaEnrichmentActive = true;
    function current() { return request === view.mediaRequest && source === view.source && profile === view.profile && view.screen === 'media'; }
    query('media.enrich', {items:batch.map(function (state) { return state.item; })}).then(function (items) {
      if (!current()) return;
      var updated = Object.create(null);
      array(items).forEach(function (item) { updated[JSON.stringify([item.kind,item.id])] = item; });
      batch.forEach(function (state) {
        var mounted = state.card, originalItem = state.item, value = updated[state.key];
        if (mediaMetadata[state.key] !== state || !mounted || !originalItem) return;
        var hadMeta = !!(mounted.item.year || mounted.item.rating);
        rememberMediaMetadata(state.key, state);
        if (!value) return;
        var repaint = ['poster','title','year','rating'].some(function (field) { return Object.prototype.hasOwnProperty.call(value,field) && value[field] !== mounted.item[field]; });
        Object.keys(value).forEach(function (field) { originalItem[field] = value[field]; mounted.item[field] = value[field]; });
        if (mounted.seriesIndex < firstChanged && hadMeta !== !!(mounted.item.year || mounted.item.rating)) firstChanged = mounted.seriesIndex;
        if (repaint && mounted.node.parentNode) renderMediaCard(mounted.node, mounted.item);
      });
      if (layout && firstChanged < layout.count) { layout.count = firstChanged; seriesList.window = null; scheduleSeriesScroll(); }
    }).catch(function () {
      if (current()) {
        batch.forEach(function (state) {
          rememberMediaMetadata(state.key, state, true);
        });
        mediaEnrichmentBlocked = true;
      }
    }).then(function () {
      batch.forEach(function (state) { if (mediaMetadata[state.key] !== true) { state.card = null; state.item = null; } });
      mediaEnrichmentActive = false; pumpMediaEnrichment();
    });
  }
  function enrichMediaCards(cards) {
    var request = view.mediaRequest, source = view.source, profile = view.profile;
    if (view.screen !== 'media' || !source) return;
    if (mediaMetadataRequest !== request || mediaMetadataSource !== source || mediaMetadataProfile !== profile) resetMediaMetadata(request, source, profile);
    mediaEnrichmentBlocked = false;
    var visibleCards = Object.create(null);
    cards.forEach(function (card) {
      var item = card.item;
      if (item.kind === 'movie' || item.kind === 'series') visibleCards[JSON.stringify([item.kind,item.id])] = card;
    });
    mediaEnrichmentQueue = mediaEnrichmentQueue.filter(function (state) {
      var card = visibleCards[state.key];
      if (!card) { if (mediaMetadata[state.key] === state) delete mediaMetadata[state.key]; return false; }
      state.card = card; delete visibleCards[state.key]; return true;
    });
    Object.keys(visibleCards).forEach(function (key) {
      var card = visibleCards[key], state = mediaMetadata[key];
      if (state === true) return;
      if (state && state.status === 'active') { state.card = card; return; }
      if (state && state.status === 'queued') { state.card = card; return; }
      if (state && state.status === 'failed') { state.status = 'queued'; state.card = card; mediaEnrichmentQueue.push(state); return; }
      state = {key:key,status:'queued',card:card}; mediaMetadata[key] = state; mediaEnrichmentQueue.push(state);
    });
    pumpMediaEnrichment();
  }
  function showMedia(kind, favoritesData) {
    if (!view.source && kind !== 'favorites' || view.screen === 'media' && view.mediaKind === kind) return;
    if (kind === 'favorites' && !favoritesData) {
      var profileRequest = view.request, mediaRequest = ++view.mediaRequest;
      resetMediaMetadata(mediaRequest, view.source, view.profile);
      function currentRequest() { return profileRequest === view.request && mediaRequest === view.mediaRequest; }
      return query('favorites.list').then(function (data) {
        if (currentRequest()) showMedia(kind, data);
      }).catch(function (error) {
        if (currentRequest()) return favoriteError(error, null, function () { showMedia(kind); });
      });
    }
    window.clearTimeout(mediaSearchTimer); mediaSearchTimer = null;
    var request = ++view.mediaRequest, sourceRequest = view.request;
    resetMediaMetadata(request, view.source, view.profile);
    function current() { return request === view.mediaRequest && sourceRequest === view.request && view.mediaKind === kind && view.screen === 'media'; }
    view.mediaKind = kind; view.mediaCategory = null; view.mediaPage = 1; view.mediaSlice = 0; byId('media-search').value = '';
    byId('media-view').setAttribute('data-kind', kind);
    var categoryList = byId('media-categories'), categoryPane = categoryList.parentNode;
    categoryPane.hidden = kind === 'favorites'; categoryPane.lastCategory = categoryPane.browseFocus = null;
    view.mediaCategories = []; categoryList.scrollTop = 0;
    text(byId('media-title'), kind === 'movie' ? t("Movies") : kind === 'series' ? t("Series") : t("Favorites")); text(byId('media-kind-label'), kind === 'favorites' ? t("Your library") : t("On demand"));
    showScreen('media', byId('media-search')); clear(byId('media-items')); byId('media-history').hidden = true;
    byId('media-pagination').hidden = kind === 'series'; byId('media-loading').hidden = true; byId('media-retry').hidden = true; seriesList = null;
    byId('media-previous').disabled = true; byId('media-next').disabled = true;
    if (kind === 'favorites') { view.favorites = array(favoritesData); renderFavoriteItems(); }
    else {
      renderMediaCategories();
      query('catalog.categories', { kind: kind }).then(function (data) {
        if (!current()) return;
        view.mediaCategories = array(data); renderMediaCategories(); fetchMedia();
      }).catch(function (error) { if (current()) report(error); });
    }
  }
  function renderMediaCategories() {
    var list = byId('media-categories');
    renderCategoryMenu(list, view.mediaCategories, view.mediaCategory, t('All categories'), function (id) {
      if (id === view.mediaCategory && (view.mediaKind === 'series' || view.mediaPage === 1 && view.mediaSlice === 0) && !mediaSearchTimer) return;
      view.mediaCategory = id; view.mediaPage = 1; view.mediaSlice = 0;
      list.parentNode.browseFocus = null;
      if (view.mediaKind === 'movie') clear(byId('media-items'));
      byId('media-view').querySelector('.media-panel').scrollTop = 0;
      updateLockButtons(); fetchMedia(true);
    });
    updateLockButtons();
  }
  function fetchMedia(keepFocus) {
    window.clearTimeout(mediaSearchTimer); mediaSearchTimer = null;
    var args = { kind: view.mediaKind, categoryId: view.mediaCategory, page: view.mediaPage, query: byId('media-search').value }, source = view.source;
    var key = JSON.stringify([view.request, source && source.id, args]);
    if (mediaStart && mediaStart.key === key && mediaStart.request === view.mediaRequest) return mediaStart.promise;
    var request = ++view.mediaRequest, start = { key: key, request: request }; mediaStart = start;
    resetMediaMetadata(request, source, view.profile);
    function current() { return request === view.mediaRequest && source === view.source && view.screen === 'media' && args.kind === view.mediaKind && args.categoryId === view.mediaCategory && args.page === view.mediaPage && args.query === byId('media-search').value; }
    if (args.kind === 'series') {
      seriesList = {request:request,source:source,categoryId:args.categoryId,query:args.query,shown:0,keys:Object.create(null),ready:false,loading:true,failed:false,paused:false};
      view.mediaItems = []; view.mediaHasMore = false; clear(byId('media-items')); byId('media-view').querySelector('.media-panel').scrollTop = 0;
      byId('media-loading').hidden = false; byId('media-retry').hidden = true; byId('media-empty').hidden = true;
    }
    status(t("Loading…"), false, true);
    start.promise = query('catalog.items', args).then(function (data) {
      if (!current()) return;
      view.mediaItems = array(data); view.mediaPage = data.page || view.mediaPage; view.mediaHasMore = !!data.hasMore;
      if (args.kind === 'series') { seriesList.loading = false; seriesList.ready = true; }
      if (view.mediaSlice < 0) view.mediaSlice = Math.max(0, Math.ceil(view.mediaItems.length / pageSize) - 1);
      renderMediaBuffer(); status('');
      var active = document.activeElement, search = byId('media-search');
      if (!keepFocus && !(active && active.classList.contains('category-button')) && !(active === search && !search.readOnly)) focus(byId('media-items').querySelector('button') || search);
    }).catch(function (error) { if (current()) { if (args.kind === 'series') { seriesList.loading = false; seriesList.failed = true; renderSeriesLoading(); } report(error); } }).then(function () { if (mediaStart === start) mediaStart = null; });
    return start.promise;
  }
  function renderMediaItems(items) {
    var parent = byId('media-items'), cards = []; clear(parent); items.forEach(function (entry) { var node = mediaCard(entry); parent.appendChild(node); cards.push({item:entry,node:node}); });
    byId('media-empty').hidden = !!items.length; byId('clear-media-search').hidden = !byId('media-search').value;
    enrichMediaCards(cards);
  }
  function renderMediaBuffer() {
    if (view.mediaKind === 'series') { appendSeriesItems(); scheduleSeriesScroll(); return; }
    var parts = Math.max(1, Math.ceil(view.mediaItems.length / pageSize)); view.mediaSlice = Math.max(0, Math.min(view.mediaSlice, parts - 1));
    renderMediaItems(view.mediaItems.slice(view.mediaSlice * pageSize, (view.mediaSlice + 1) * pageSize));
    byId('media-previous').disabled = view.mediaPage <= 1 && view.mediaSlice === 0;
    byId('media-next').disabled = !view.mediaHasMore && view.mediaSlice + 1 >= parts;
    text(byId('media-page'), t('Page {page}', { page: view.mediaPage }) + (parts > 1 ? ' · ' + (view.mediaSlice + 1) + ' / ' + parts : ''));
  }
  function seriesCurrent(list) {
    return list && list === seriesList && list.request === view.mediaRequest && list.source === view.source && view.screen === 'media' && view.mediaKind === 'series' && list.categoryId === view.mediaCategory && list.query === byId('media-search').value;
  }
  function renderSeriesLoading() {
    var list = seriesList; if (!seriesCurrent(list)) return;
    byId('media-loading').hidden = !list.loading; byId('media-retry').hidden = !list.failed && !list.paused;
    text(byId('media-retry'), t(list.failed ? 'Retry' : 'Load more'));
    byId('media-empty').hidden = !!(list.items && list.items.length) || list.loading || list.failed || view.mediaHasMore;
  }
  function appendSeriesItems() {
    var list = seriesList; if (!seriesCurrent(list)) return;
    var end = Math.min(view.mediaItems.length, list.shown + pageSize); if (!list.items) list.items = [];
    for (var i = list.shown; i < end; i++) {
      var item = view.mediaItems[i], key = JSON.stringify([item.kind,item.id]);
      if (!list.keys[key]) { list.items.push(item); list.keys[key] = true; }
    }
    list.shown = end; renderSeriesWindow(); renderSeriesLoading(); byId('clear-media-search').hidden = !byId('media-search').value;
  }
  function seriesNode(index) { return byId('media-items').querySelector('[data-series-index="' + index + '"]'); }
  function renderSeriesWindow(target) {
    var list = seriesList; if (!seriesCurrent(list) || !list.items || !list.items.length || dialogs.length || view.player) return;
    var parent = byId('media-items'), panel = byId('media-view').querySelector('.media-panel'), scroll = panel.scrollTop;
    var sample = parent.querySelector('.media-card');
    if (!sample) { sample = mediaCard(list.items[0]); sample.setAttribute('data-series-index', '0'); parent.appendChild(sample); }
    var layout = list.layout;
    if (!layout || layout.width !== parent.clientWidth) {
      var cardStyle = window.getComputedStyle(sample), gridStyle = window.getComputedStyle(parent);
      var poster = sample.querySelector('.media-poster, .poster-placeholder'), title = sample.querySelector('.media-card-title');
      var meta = sample.querySelector('.media-card-meta'), probe = !meta;
      if (probe) { meta = element('span', 'media-card-meta', '0'); sample.appendChild(meta); }
      var metaHeight = parseFloat(window.getComputedStyle(meta).height); if (probe) sample.removeChild(meta);
      var base = parseFloat(window.getComputedStyle(poster).height) + parseFloat(window.getComputedStyle(title).height) +
        parseFloat(cardStyle.paddingTop) + parseFloat(cardStyle.paddingBottom) + parseFloat(cardStyle.borderTopWidth) + parseFloat(cardStyle.borderBottomWidth);
      var columns = Math.max(1, Math.floor((parent.clientWidth - parseFloat(gridStyle.paddingLeft) - parseFloat(gridStyle.paddingRight) + .01) /
        (sample.offsetWidth + parseFloat(cardStyle.marginRight))));
      layout = list.layout = {width:parent.clientWidth,columns:columns,base:base,meta:metaHeight,margin:parseFloat(cardStyle.marginBottom),padding:parseFloat(gridStyle.paddingTop),offsets:[0],count:0};
    }
    var offsets = layout.offsets, rows = Math.ceil(list.items.length / layout.columns);
    // Only the last partial row and newly appended rows need new measurements.
    for (var row = Math.floor(layout.count / layout.columns); row < rows; row++) {
      var height = layout.base;
      for (var cell = row * layout.columns; cell < Math.min(list.items.length, (row + 1) * layout.columns); cell++) {
        var item = list.items[cell]; if (item.year || item.rating) { height += layout.meta; break; }
      }
      offsets[row + 1] = offsets[row] + Math.round(height * 64) / 64 + layout.margin;
    }
    layout.count = list.items.length;
    var panelRect = panel.getBoundingClientRect(), gridRect = parent.getBoundingClientRect();
    var viewport = byId('ui-viewport'), scale = Number(viewport && viewport.getAttribute('data-ui-scale')) || panelRect.height / panel.offsetHeight || 1;
    var local = Math.max(0, -(gridRect.top - panelRect.top) / scale - layout.padding);
    var first = 0, high = rows;
    while (first < high) { var middle = Math.floor((first + high) / 2); if (offsets[middle + 1] <= local) first = middle + 1; else high = middle; }
    if (typeof target === 'number') first = Math.floor(target / layout.columns);
    var windowRows = Math.ceil(panel.clientHeight / (layout.base + layout.margin)) + 4;
    var start = Math.max(0, Math.min(rows - windowRows, first - 2)), end = Math.min(rows, start + windowRows);
    var active = document.activeElement, pinned = active && parent.contains(active) ? Number(active.getAttribute('data-series-index')) : -1;
    var pinnedRow = pinned >= 0 ? Math.floor(pinned / layout.columns) : -1;
    var pin = pinnedRow < start || pinnedRow >= end ? pinnedRow : -1, cached = list.window;
    if (cached && cached.layout === layout && cached.start === start && cached.end === end && cached.pin === pin && cached.count === list.items.length) return;
    var desired = [], cards = [], retained = Object.create(null), previous = 0;
    for (var nextRow = 0; nextRow < rows;) {
      if (nextRow < start && nextRow !== pinnedRow) { nextRow = pinnedRow >= nextRow && pinnedRow < start ? pinnedRow : start; continue; }
      if (nextRow >= end && nextRow !== pinnedRow) { if (pinnedRow >= nextRow) { nextRow = pinnedRow; continue; } break; }
      if (nextRow > previous) { var gap = element('div', 'series-spacer'); gap.setAttribute('aria-hidden', 'true'); gap.style.height = (offsets[nextRow] - offsets[previous]) + 'px'; desired.push(gap); }
      for (var index = nextRow * layout.columns; index < Math.min(list.items.length, (nextRow + 1) * layout.columns); index++) {
        var node = seriesNode(index) || mediaCard(list.items[index]); node.setAttribute('data-series-index', String(index)); retained[index] = true; desired.push(node); cards.push({item:list.items[index],node:node,seriesIndex:index});
      }
      previous = ++nextRow;
    }
    if (previous < rows) { var tail = element('div', 'series-spacer'); tail.setAttribute('aria-hidden', 'true'); tail.style.height = (offsets[rows] - offsets[previous]) + 'px'; desired.push(tail); }
    // Retain overlapping cards (especially the focused card) in place: moving a
    // focused node through a fragment would blur it on older TV Chromium builds.
    for (var child = parent.firstChild; child;) {
      var following = child.nextSibling, value = child.getAttribute('data-series-index');
      if (value === null || !retained[value]) parent.removeChild(child); child = following;
    }
    var before = null;
    for (var position = desired.length - 1; position >= 0; position--) { if (desired[position].parentNode !== parent) parent.insertBefore(desired[position], before); before = desired[position]; }
    parent.setAttribute('data-series-count', String(list.items.length)); panel.scrollTop = scroll;
    list.window = {layout:layout,start:start,end:end,pin:pin,count:list.items.length};
    enrichMediaCards(cards);
  }
  function loadSeriesMore() {
    var list = seriesList;
    if (!seriesCurrent(list) || dialogs.length || view.player || mediaSearchTimer) return Promise.resolve();
    if (list.loading) return list.promise || Promise.resolve();
    if (!list.ready) return fetchMedia();
    if (list.failed) status('');
    var restoreFocus = document.activeElement === byId('media-retry');
    list.failed = false; list.paused = false; byId('media-retry').hidden = true;
    if (list.shown < view.mediaItems.length) { appendSeriesItems(); scheduleSeriesScroll(); return Promise.resolve(); }
    if (!view.mediaHasMore) return Promise.resolve();
    var page = view.mediaPage + 1, before = list.items.length;
    list.loading = true; renderSeriesLoading();
    list.promise = query('catalog.items', {kind:'series',categoryId:list.categoryId,page:page,query:list.query}).then(function (data) {
      if (!seriesCurrent(list)) return;
      view.mediaItems = view.mediaItems.concat(array(data)); view.mediaPage = data.page || page; view.mediaHasMore = !!data.hasMore;
      list.loading = false; appendSeriesItems();
      // Empty/duplicate filtered pages may still have later provider pages.
      // Leave an explicit continuation instead of draining them automatically.
      list.paused = list.items.length === before && view.mediaHasMore; renderSeriesLoading();
      if (!list.paused) scheduleSeriesScroll();
    }).catch(function (error) {
      if (!seriesCurrent(list)) return; list.loading = false; list.failed = true; renderSeriesLoading(); report(error);
    }).then(function () {
      if (!seriesCurrent(list)) return; list.promise = null;
      if (restoreFocus && (document.activeElement === byId('media-retry') || document.activeElement === document.body)) {
        if (list.failed || list.paused) focus(byId('media-retry'));
        else { var index = Math.min(before, list.items.length - 1); renderSeriesWindow(index); focus(seriesNode(index)); }
      }
    });
    return list.promise;
  }
  function scheduleSeriesScroll() {
    if (seriesScrollScheduled || !seriesCurrent(seriesList)) return; seriesScrollScheduled = true;
    afterLoadingPaint().then(function () {
      seriesScrollScheduled = false; var list = seriesList;
      if (!seriesCurrent(list) || dialogs.length || view.player) return;
      renderSeriesWindow();
      if (list.loading || list.failed || list.paused) return;
      var panel = byId('media-view').querySelector('.media-panel');
      if (panel.scrollTop + panel.clientHeight >= panel.scrollHeight - Math.max(120, panel.clientHeight / 2)) loadSeriesMore();
    });
  }
  function moveSeries(key, active) {
    if (dialogs.length || view.player || !seriesCurrent(seriesList) || !active || active.getAttribute('data-series-index') === null) return false;
    var list = seriesList, index = Number(active.getAttribute('data-series-index')), columns = list.layout.columns;
    var next = index + (key === 40 ? columns : key === 38 ? -columns : key === 37 ? -1 : 1);
    if (next < 0 || key === 37 && index % columns === 0 || key === 39 && index % columns === columns - 1 && next < list.items.length) return false;
    if (next < list.items.length) { if (seriesNode(next)) return false; renderSeriesWindow(next); focus(seriesNode(next)); return true; }
    if (key !== 39 && key !== 40 || !view.mediaHasMore && list.shown >= view.mediaItems.length) return false;
    loadSeriesMore().then(function () {
      if (seriesCurrent(list) && document.activeElement === active && !dialogs.length && !view.player) { var target = Math.min(next, list.items.length - 1); renderSeriesWindow(target); focus(seriesNode(target)); }
    });
    return true;
  }
  function mediaPage(delta) {
    if (mediaSearchTimer) { window.clearTimeout(mediaSearchTimer); mediaSearchTimer = null; view.mediaPage = 1; view.mediaSlice = 0; if (view.mediaKind === 'favorites') renderFavoriteItems(); else fetchMedia(); return; }
    if (view.mediaKind === 'favorites') { view.mediaPage += delta; renderFavoriteItems(); }
    else {
      var next = view.mediaSlice + delta, parts = Math.max(1, Math.ceil(view.mediaItems.length / pageSize));
      if (next >= 0 && next < parts) { view.mediaSlice = next; renderMediaBuffer(); focus(byId('media-items').querySelector('button')); }
      else { view.mediaPage += delta; view.mediaSlice = delta < 0 ? -1 : 0; fetchMedia(); }
    }
  }
  function renderFavoriteItems() {
    var term = byId('media-search').value.toLowerCase();
    var filtered = view.favorites.filter(function (entry) { var item = entry.item || entry.channel || entry; return !term || String(item.title || item.name).toLowerCase().indexOf(term) >= 0; });
    var pages = Math.max(1, Math.ceil(filtered.length / pageSize)); view.mediaPage = Math.max(1, Math.min(view.mediaPage, pages));
    renderMediaItems(filtered.slice((view.mediaPage - 1) * pageSize, view.mediaPage * pageSize));
    byId('media-previous').disabled = view.mediaPage <= 1; byId('media-next').disabled = view.mediaPage >= pages; text(byId('media-page'), view.mediaPage + ' / ' + pages);
    if (!(document.activeElement === byId('media-search') && !byId('media-search').readOnly)) focus(byId('media-items').querySelector('button') || byId('media-search'));
  }
  function contextFor(sourceId, current) {
    if (!sourceId || view.source && view.source.id === sourceId) return Promise.resolve();
    return query('sources.load', { id: sourceId }).then(function (catalog) { if (!current()) throw cancelled(); clearPlaybackPresentation(); setCatalog(catalog, catalog.source); });
  }
  function openEntry(entry) {
    var args = contentArgs(entry); if (args.channel && view.screen !== 'home') { playContent(args); return; }
    var key = JSON.stringify([args.sourceId, (args.item || args.channel).kind, (args.item || args.channel).id]);
    if (detailsStart && detailsStart.key === key && detailsStart.current()) return detailsStart.promise;
    var request = view.request, mediaRequest = view.mediaRequest, screen = view.screen, start = {key:key}; detailsStart = start;
    function current() { return detailsStart === start && request === view.request && mediaRequest === view.mediaRequest && screen === view.screen && !view.player; }
    start.current = current;
    if (args.channel) {
      start.promise = contextFor(args.sourceId, current).then(function () {
        if (!current()) throw cancelled();
        showLive();
        return playContent(args);
      }).catch(function (error) { if (current()) report(error); }).then(function () {
        if (detailsStart === start) detailsStart = null;
        pumpMediaEnrichment();
      });
      return start.promise;
    }
    status(t("Loading details…"), false, true);
    start.promise = contextFor(args.sourceId, current).then(function () {
      if (!current()) return;
      status('');
      var pending = Promise.resolve().then(function () { return query('media.details', {item:args.item}); });
      showDetails(args.item, args.sourceId, args.item, pending);
    }).catch(function (error) { if (current()) report(error); }).then(function () { if (detailsStart === start) detailsStart = null; pumpMediaEnrichment(); });
    return start.promise;
  }
  function showDetails(item, sourceId, originalItem, pending) {
    sourceId = sourceId || view.source && view.source.id;
    var record = dialog(item.title, true), scroll = element('div', 'details-scroll'), hero = element('div', 'details-hero');
    record.mediaDetails = true; record.item = item; record.sourceId = sourceId; record.request = view.request; record.profileId = view.profile && view.profile.id; record.seasons = [];
    record.node.classList.add('media-details'); record.node.setAttribute('data-kind', item.kind); record.scroll = scroll;
    var close = button('×', 'button details-close', function () { closeDialog(true, record); }); close.setAttribute('aria-label', t('Close details')); record.node.appendChild(close); record.close = close;
    var backdrop, backdropUrl, shade = element('div', 'details-hero-shade');
    hero.appendChild(shade);
    var heroContent = element('div', 'details-hero-content'), copy = element('div', 'details-copy'), badges = element('div', 'details-badges'), actions = element('div', 'details-actions');
    var heading = element('p', 'details-window-title');
    heading.appendChild(element('strong', '', 'TVBro')); heading.appendChild(element('span', '', ' / ' + t('Information')));
    copy.appendChild(heading);
    copy.appendChild(element('p', 'details-kind', t(item.kind === 'series' ? 'Series' : item.kind === 'season' ? 'Season' : item.kind === 'episode' ? 'Episode' : 'Movie')));
    var title = element('h1', 'details-title', item.title);
    copy.appendChild(title); copy.appendChild(badges);
    var description = element('p', 'details-description');
    description.tabIndex = 0; description.setAttribute('data-nav', ''); copy.appendChild(description);
    copy.appendChild(actions); heroContent.appendChild(copy); hero.appendChild(heroContent); scroll.appendChild(hero);
    var content = element('div', 'details-content'); record.content = content; scroll.appendChild(content); record.body.appendChild(scroll);
    var primary;
    if (item.kind === 'series' || item.kind === 'season') {
      record.series = element('div', 'details-seasons'); record.series.appendChild(element('h2', '', t('Episodes'))); content.appendChild(record.series);
      primary = button(t('View episodes'), 'button button-primary details-primary', function () {
        if (record.seriesContinuation && record.seriesHasResume) chooseResume(record.seriesContinuation, record.sourceId, record);
        else if (record.seriesContinuation) startDetailsPlayback(record, record.seriesContinuation, 'beginning');
        else focus((record.activeSeason || record.seasons[0] || {}).header || close);
      });
      if (item.kind === 'series') {
        record.seriesProgressRevision = 0;
        record.seriesProgress = element('div', 'details-series-progress'); record.seriesProgress.hidden = true;
        record.seriesWatched = element('p', 'details-series-watched'); record.seriesLatest = element('p', 'details-series-latest'); record.seriesNext = element('p', 'details-series-next');
        record.seriesProgress.appendChild(record.seriesWatched); record.seriesProgress.appendChild(record.seriesLatest); record.seriesProgress.appendChild(record.seriesNext);
        copy.appendChild(record.seriesProgress);
        record.browseEpisodes = button(t('View episodes'), 'button details-browse-episodes', function () { focus((record.activeSeason || record.seasons[0] || {}).header || close); });
        record.browseEpisodes.hidden = true;
      }
      loadDetailsSeasons(record);
    } else {
      primary = button(t('Play'), 'button button-primary', function () {
        if (primary.fromBeginning) startDetailsPlayback(record, item, 'beginning');
        else chooseResume(item, sourceId, record, true);
      });
      var fromStart = button(t('From start'), 'button', function () { startDetailsPlayback(record, item, 'beginning'); }); fromStart.hidden = true;
      actions.appendChild(primary); actions.appendChild(fromStart);
      query('media.progress', {items:[item],sourceId:sourceId}).then(function (data) {
        if (!detailsCurrent(record)) return;
        var saved = data.positions && data.positions[item.id];
        if (saved && saved.position > 0 && !saved.finished) {
          text(primary, t('Resume from {position}', {position:time(saved.position)})); fromStart.hidden = false;
        } else primary.fromBeginning = true;
      }).catch(function () {});
    }
    record.primary = primary;
    if (!primary.parentNode) actions.appendChild(primary);
    if (record.browseEpisodes) actions.appendChild(record.browseEpisodes);
    var refresh = button(t('Refresh details'), 'button', function () {
      refresh.disabled = true;
      query('media.refresh', {item:originalItem || item}).then(function (updated) {
        if (!detailsCurrent(record)) return;
        closeDialog(false, record); showDetails(updated || item, sourceId, originalItem || item);
      }).catch(function (error) { if (detailsCurrent(record)) text(record.error, message(error, t('Could not refresh details.'))); }).then(function () { refresh.disabled = false; });
    });
    var trailer;
    if ((item.trailerUrl || pending) && cap('trailer')) {
      trailer = button('', 'button', function () { query('media.trailer', {item:item}).catch(function (error) { if (detailsCurrent(record)) text(record.error, message(error, t('Could not open the trailer or YouTube.'))); }); });
      actions.appendChild(trailer);
    }
    if (cap('favorites')) {
      record.favoriteRevision = 0;
      var favorite = button(t('♡ Favorites'), 'button', function () {
        var revision = ++record.favoriteRevision; favorite.disabled = true;
        query('favorites.toggle', {item:item,sourceId:sourceId}).then(function (data) { if (detailsCurrent(record) && revision === record.favoriteRevision) text(favorite, data.favorite ? t('♥ Favorites') : t('♡ Favorites')); }).catch(function (error) { if (detailsCurrent(record)) return favoriteError(error, record); }).then(function () { favorite.disabled = false; });
      }); actions.appendChild(favorite);
      query('favorites.list', {silent:true}).then(function (rows) {
        if (!detailsCurrent(record) || record.favoriteRevision) return;
        var saved = array(rows).some(function (row) { var entry = row.item || {}; return row.sourceId === sourceId && entry.id === item.id && entry.kind === item.kind; });
        text(favorite, saved ? t('♥ Favorites') : t('♡ Favorites'));
      }).catch(function () {});
    }
    if (view.parental && view.parental.enabled && (item.kind === 'movie' || item.kind === 'series')) actions.appendChild(button(t('Lock / unlock item'), 'button', function () { parentalToggle('channel', item.id, item.kind, record); }));
    var information = element('div'); content.appendChild(information);
    var footer = element('div', 'details-footer'); content.appendChild(footer);
    var sourceHints = element('p', 'muted'), sourceTitle = element('p', 'muted');
    footer.appendChild(sourceHints); footer.appendChild(sourceTitle);
    var metadataStatus = element('p', 'muted details-metadata-status');
    metadataStatus.setAttribute('role', 'status'); footer.appendChild(metadataStatus);
    var metadataRetry = button(t('Retry details'), 'button details-metadata-retry', function () {
      if (metadataRetry.disabled) return;
      metadataRetry.disabled = true; metadataRetry.hidden = true; text(metadataStatus, t('Loading provider details…'));
      query('media.details', {item:originalItem || item}).then(function (updated) {
        if (!detailsCurrent(record)) return;
        item = updated || item; record.item = item; paintDetails();
      }).catch(function (error) {
        if (detailsCurrent(record)) { text(metadataStatus, message(error, t('Could not refresh details.'))); metadataRetry.hidden = false; }
      }).then(function () { metadataRetry.disabled = false; });
    });
    metadataRetry.hidden = true; record.metadataStatus = metadataStatus; record.metadataRetry = metadataRetry;
    footer.appendChild(metadataRetry); footer.appendChild(refresh);
    function paintDetails() {
      var artwork = item.backdrop || item.poster;
      if (artwork !== backdropUrl) {
        if (backdrop) hero.removeChild(backdrop);
        backdrop = artwork ? image(artwork, 'details-backdrop', hero, item) : null;
        if (backdrop) hero.insertBefore(backdrop, shade);
        backdropUrl = artwork;
      }
      text(title, item.title); clear(badges);
      [item.year, runtimeLabel(detailsDuration(item)), item.rating ? '★ ' + item.rating : ''].forEach(function (value) { if (value) badges.appendChild(element('span', 'details-badge', value)); });
      description.hidden = !item.description; text(description, item.description || '');
      if (trailer) {
        trailer.hidden = !item.trailerUrl;
        text(trailer, t(item.hasTrailer === false ? 'Find trailer on YouTube' : 'Watch trailer'));
      }
      sourceHints.hidden = !(item.sourceHints && item.sourceHints.length); text(sourceHints, sourceHints.hidden ? '' : item.sourceHints.join(' · '));
      sourceTitle.hidden = !item.sourceTitle || item.sourceTitle === item.title; text(sourceTitle, sourceTitle.hidden ? '' : t('Source title: {title}', {title:item.sourceTitle}));
      var focusedDetail = information.contains(document.activeElement) && document.activeElement;
      clear(information); renderDetailsInformation(information, item);
      if (focusedDetail) {
        var controls = information.querySelectorAll('[data-nav]'), target = controls[0] || refresh;
        for (var i = 0; i < controls.length; i++) {
          if (focusedDetail.detailsFocusKey === controls[i].detailsFocusKey) { target = controls[i]; break; }
        }
        focus(target);
      }
      var savedMetadata = item.extra && item.extra.metadata;
      text(metadataStatus, t(savedMetadata && (savedMetadata.tvdb || savedMetadata.tvmaze || savedMetadata.wikimedia) ? 'Details from your provider and saved metadata.' : 'Details from your provider.'));
    }
    paintDetails();
    if (pending) {
      text(metadataStatus, t('Loading provider details…'));
      pending.then(function (updated) {
        if (!detailsCurrent(record)) return;
        item = updated || item; record.item = item; paintDetails();
      }).catch(function (error) {
        if (detailsCurrent(record)) { text(metadataStatus, message(error, t('Could not refresh details.'))); metadataRetry.hidden = false; }
      });
    }
    focus(primary); return record;
  }
  function detailsDuration(item) { return item.info ? item.info.durationSeconds : item.durationSeconds; }
  function runtimeLabel(seconds) { return Number(seconds) > 0 ? Math.max(1, Math.round(Number(seconds) / 60)) + ' min' : ''; }
  function episodeNumberLabel(item) {
    return item.seasonNumber != null && item.episodeNumber != null
      ? t('S{season}E{episode}', {season:item.seasonNumber,episode:item.episodeNumber}) : item.title;
  }
  function episodeSummaryLabel(item) {
    var number = episodeNumberLabel(item); return number === item.title ? item.title : number + ', ' + item.title;
  }
  function updateSeriesProgress(record) {
    if (!detailsCurrent(record)) return Promise.resolve();
    if (!record.seriesProgress) {
      selectDetailsSeason(record, null);
      return Promise.resolve();
    }
    var revision = ++record.seriesProgressRevision;
    return query('media.seriesProgress', {item:record.item,sourceId:record.sourceId}).then(function (data) {
      if (!detailsCurrent(record) || revision !== record.seriesProgressRevision || record.sourceId !== (view.source && view.source.id)) return;
      var latest = data.latestEpisode, position = data.latestPosition, next = data.complete ? null : data.nextEpisode;
      var scroll = record.scroll.scrollTop;
      record.seriesContinuation = next || null;
      record.seriesHasResume = !!(latest && next && next.id === latest.id && position && position.position > 0 && !position.finished);
      record.seriesResumeAllowed = data.resumeAllowed === true && record.seriesHasResume;
      record.seriesProgress.hidden = !latest || !position;
      text(record.seriesWatched, t('Watched episodes: {count}', {count:data.watchedCount || 0}));
      text(record.seriesLatest, latest ? t('Last watched: {episode}', {episode:episodeSummaryLabel(latest)}) : '');
      record.seriesNext.hidden = !data.complete && !next;
      text(record.seriesNext, data.complete ? t('All available episodes watched') : next
        ? record.seriesResumeAllowed ? t('Resume from {position}', {position:time(position.position)})
          : t('Next episode: {episode}', {episode:episodeSummaryLabel(next)}) : '');
      text(record.primary, next ? t(record.seriesResumeAllowed ? 'Resume {episode}' : 'Play {episode}', {episode:episodeNumberLabel(next)}) : t('View episodes'));
      if (!next && document.activeElement === record.browseEpisodes) focus(record.primary);
      record.browseEpisodes.hidden = !next;
      record.scroll.scrollTop = scroll;
      selectDetailsSeason(record, next || latest);
    }).catch(function () {
      if (detailsCurrent(record) && revision === record.seriesProgressRevision) selectDetailsSeason(record, null);
    });
  }
  function detailsCurrent(record) {
    return !record.closed && record.request === view.request && record.profileId === (view.profile && view.profile.id) && (dialogs.indexOf(record) >= 0 || suspendedDetails && suspendedDetails.records.indexOf(record) >= 0);
  }
  function renderDetailsInformation(parent, item) {
    var info = item.info || {}, rows = element('div', 'details-info-grid');
    var grid = element('div', 'details-information'), section = element('section', 'details-section');
    parent.appendChild(grid);
    function row(label, value) {
      if (Array.isArray(value)) value = value.join(', ');
      if (!value) return;
      var node = element('div', 'details-info-row'); node.tabIndex = 0; node.setAttribute('data-nav', ''); node.detailsFocusKey = label;
      node.appendChild(element('span', 'details-info-label', t(label))); node.appendChild(element('span', 'details-info-value', value)); rows.appendChild(node);
    }
    if (item.kind === 'episode') {
      row('Air date', info.airDate); row('Guest cast', info.guestCast); row('Crew', info.crew);
      if (!rows.children.length) grid.appendChild(element('p', 'muted', t('No additional episode information.')));
    } else {
      row('Original title', info.originalTitle); row('Genres', info.genres); row('Director', info.directors); row('Creators', info.creators); row('Country', info.countries); row('Release date', info.releaseDate); row('Duration', runtimeLabel(detailsDuration(item)));
      row('Screenplay', info.writers); row('Producers', info.producers); row('Awards won', info.awards);
    }
    if (rows.children.length) { section.appendChild(element('h2', '', t('Information'))); section.appendChild(rows); grid.appendChild(section); }
    if (info.cast && info.cast.length) {
      var castSection = element('section', 'details-section details-cast-section'), cast = element('div', 'details-cast'); castSection.appendChild(element('h2', '', t('Cast')));
      info.cast.forEach(function (person) {
        var node = element('div', 'details-person'); node.tabIndex = 0; node.setAttribute('data-nav', '');
        node.detailsFocusKey = JSON.stringify([person.name, person.role]);
        var portrait = element('span', 'details-person-portrait'); node.appendChild(portrait);
        if (person.photoUrl) image(person.photoUrl, 'details-person-photo', portrait, null, person.photoFallbackUrls);
        node.appendChild(element('span', 'details-person-name', person.name)); if (person.role) node.appendChild(element('span', 'details-person-role', person.role)); cast.appendChild(node);
      }); castSection.appendChild(cast); grid.appendChild(castSection);
    }
    var metadata = item.extra && item.extra.metadata, tvmaze = metadata && metadata.tvmaze, wiki = metadata && metadata.wikimedia;
    var credits = [], shareAlike = ['CC BY-SA 4.0', 'https://creativecommons.org/licenses/by-sa/4.0/'];
    function commonsCredit(credit, label) {
      if (!credit || !/^https:\/\/commons\.wikimedia\.org\/wiki\//.test(credit.commons_url)) return;
      credits.push([label + (credit.commons_artist ? ' · ' + credit.commons_artist : ''), credit.commons_url]);
      if (credit.commons_license) credits.push([credit.commons_license,
        /^https:\/\/creativecommons\.org\//.test(credit.commons_license_url) ? credit.commons_license_url : null]);
    }
    if (tvmaze) {
      var id = Number(tvmaze.id);
      credits.push([t('TVmaze metadata (formatting adapted)'), 'https://www.tvmaze.com' + (id > 0 && Math.floor(id) === id ? (item.kind === 'episode' ? '/episodes/' : '/shows/') + id : '')], shareAlike);
    }
    if (wiki) {
      if (/^Q[1-9]\d*$/.test(wiki.id)) credits.push([t('Wikidata'), 'https://www.wikidata.org/wiki/' + wiki.id]);
      if (/^https:\/\/(?:en|pl)\.wikipedia\.org\/wiki\//.test(wiki.wikipedia_url)) credits.push([t('Wikipedia (excerpt)'), wiki.wikipedia_url], shareAlike);
      commonsCredit(wiki, 'Wikimedia Commons');
      (info.cast || []).forEach(function (person) {
        var photo = wiki.cast_photos && wiki.cast_photos[person.name.toLowerCase()];
        if (photo && photo.photo_url && (photo.photo_url === person.photoUrl || (person.photoFallbackUrls || []).indexOf(photo.photo_url) >= 0)) commonsCredit(photo, person.name);
      });
    }
    if (credits.length) {
      var attribution = element('p', 'muted details-attribution');
      credits.forEach(function (pair, index) {
        if (index) attribution.appendChild(element('span', '', ' · '));
        var link = element(pair[1] ? 'a' : 'span', '', pair[0]);
        if (pair[1]) {
          link.setAttribute('href', pair[1]);
          link.setAttribute('target', '_blank');
          link.setAttribute('rel', 'noopener noreferrer');
          link.setAttribute('data-nav', ''); link.detailsFocusKey = pair[1];
        }
        attribution.appendChild(link);
      });
      parent.appendChild(attribution);
    }
  }
  function loadDetailsSeasons(record) {
    var loading = element('p', 'details-loading', t('Loading…')); record.series.appendChild(loading);
    var ready = record.item.kind === 'season' ? Promise.resolve({items:[record.item]}) : query('media.children', {item:record.item});
    ready.then(function (data) {
      if (!detailsCurrent(record)) return; loading.parentNode.removeChild(loading);
      var items = array(data);
      if (!items.length) {
        record.series.appendChild(element('p', 'details-empty', t('No episodes found')));
        return updateSeriesProgress(record);
      }
      var tabs = element('div', 'season-tabs'), panels = element('div', 'season-panels');
      record.series.appendChild(tabs); record.series.appendChild(panels);
      items.forEach(function (season) {
        var section = {record:record,item:season,items:null,cursor:0,start:0,positions:Object.create(null),progressLoaded:Object.create(null),progressRevision:0};
        section.node = element('div', 'season-section'); section.node.hidden = true;
        var title = season.seasonNumber != null && String(season.title || '').trim().toLowerCase() === 'season ' + season.seasonNumber ? t('Season {number}', {number:season.seasonNumber}) : season.title;
        section.header = button(title, 'button season-button', function () { toggleDetailsSeason(section); }); section.header.detailsSeason = section;
        section.header.setAttribute('aria-expanded', 'false');
        var meta = element('div', 'season-meta');
        section.summary = element('p', 'season-summary'); meta.appendChild(section.summary);
        if (season.description) meta.appendChild(element('p', 'season-description', season.description));
        section.rail = element('div', 'episode-rail'); section.rail.hidden = true;
        section.node.appendChild(meta); section.node.appendChild(section.rail);
        tabs.appendChild(section.header); panels.appendChild(section.node); record.seasons.push(section);
        section.rail.addEventListener('scroll', function () {
          if (!section.items || section.paintScheduled) return; section.paintScheduled = true;
          afterLoadingPaint().then(function () {
            section.paintScheduled = false; if (!detailsCurrent(record) || section.rail.hidden) return;
            var first = Math.floor(section.rail.scrollLeft / 252);
            if (first < section.start || first + 5 > section.start + 12) renderEpisodeWindow(section, first, false);
          });
        });
      });
      return updateSeriesProgress(record);
    }).catch(function (error) { if (detailsCurrent(record) && loading.parentNode) { loading.className = 'details-empty'; text(loading, message(error, t('No episodes found'))); } });
  }
  function selectDetailsSeason(record, episode) {
    if (!record.seasons.length || record.seasonChosen || record.activeSeason && !episode) return;
    var preferred = episode && record.seasons.filter(function (section) { return section.item.id === episode.parentId; })[0];
    var firstSeason = record.seasons.filter(function (section) { return section.item.seasonNumber === 1; })[0];
    var section = preferred || firstSeason || record.seasons[0];
    section.preferredEpisodeId = episode && episode.id;
    if (record.activeSeason !== section) toggleDetailsSeason(section, true);
    else if (selectDetailsEpisode(section)) {
      renderEpisodeWindow(section, section.cursor, false);
      section.rail.scrollLeft = section.cursor * 252;
    }
  }
  function selectDetailsEpisode(section) {
    if (!section.items || !section.preferredEpisodeId) return false;
    var index = section.items.map(function (item) { return item.id; }).indexOf(section.preferredEpisodeId);
    section.preferredEpisodeId = null;
    if (index < 0 || index === section.cursor) return false;
    section.cursor = index;
    return true;
  }
  function toggleDetailsSeason(section, automatic) {
    var record = section.record, active = record.activeSeason;
    var enterRail = !automatic && document.activeElement === section.header;
    var enterDefault = active === section && !record.seasonChosen && enterRail;
    if (!automatic) record.seasonChosen = true;
    if (active && !enterDefault) {
      active.header.setAttribute('aria-expanded', 'false');
      active.node.hidden = active.rail.hidden = true;
      active.savedScroll = active.rail.scrollLeft;
      clear(active.rail);
      record.activeSeason = null;
    }
    if (active === section && !enterDefault) return;
    record.activeSeason = section;
    section.enterRail = enterRail;
    section.header.setAttribute('aria-expanded', 'true');
    section.node.hidden = section.rail.hidden = false;
    function paint() {
      if (!detailsCurrent(record) || record.activeSeason !== section) return;
      var moveFocus = section.enterRail && document.activeElement === section.header;
      var parts = [];
      if (section.item.year) parts.push(section.item.year);
      parts.push(t('Episodes: {count}', {count:section.items.length}));
      text(section.summary, parts.join(' · '));
      renderEpisodeWindow(section, section.cursor, moveFocus);
      if (!moveFocus) section.rail.scrollLeft = section.savedScroll == null ? section.cursor * 252 : section.savedScroll;
    }
    if (section.items) { paint(); return; }
    clear(section.rail);
    var loading = element('p', 'details-loading', t('Loading…')); section.rail.appendChild(loading);
    if (section.loading) return;
    section.loading = true;
    query('media.children', {item:section.item}).then(function (data) {
      section.loading = false; if (!detailsCurrent(record)) return;
      section.items = array(data);
      selectDetailsEpisode(section);
      paint();
      if (record.seriesProgress) updateSeriesProgress(record);
    }).catch(function (error) {
      section.loading = false;
      if (!detailsCurrent(record) || record.activeSeason !== section) return;
      clear(section.rail);
      section.rail.appendChild(element('p', 'details-empty', message(error, t('No episodes found'))));
    });
  }
  function renderEpisodeWindow(section, index, select) {
    var items = section.items || [], rail = section.rail, retained = document.activeElement, retainedIndex = retained && retained.detailsSeason === section ? retained.episodeIndex : null;
    section.start = Math.max(0, Math.min(Math.max(0, items.length - 12), index - 2)); clear(rail);
    function spacer(count) { var node = element('span', 'episode-spacer'); node.style.width = count * 252 + 'px'; node.style.minWidth = count * 252 + 'px'; node.style.flexShrink = '0'; rail.appendChild(node); }
    spacer(section.start);
    items.slice(section.start, section.start + 12).forEach(function (item, offset) {
      var itemIndex = section.start + offset;
      var card = button('', 'episode-card', function () { section.record.seasonChosen = true; section.cursor = itemIndex; view.episodes = {parent:section.item,sourceId:section.record.sourceId}; chooseResume(item, section.record.sourceId, section.record); });
      card.setAttribute('data-episode-index', String(itemIndex)); card.detailsSeason = section; card.episodeIndex = itemIndex;
      card.addEventListener('focus', function () { section.record.seasonChosen = true; section.cursor = itemIndex; });
      var thumb = element('div', 'episode-thumb'), artwork = item.backdrop || item.poster || section.item.backdrop || section.item.poster || section.record.item.backdrop || section.record.item.poster;
      if (artwork) image(artwork, 'episode-image', thumb, item); thumb.appendChild(element('span', 'episode-play', '▶'));
      var duration = detailsDuration(item); if (duration) thumb.appendChild(element('span', 'episode-runtime', runtimeLabel(duration))); card.appendChild(thumb);
      card.appendChild(element('span', 'episode-title', (item.episodeNumber ? item.episodeNumber + '. ' : '') + item.title));
      if (item.year) card.appendChild(element('span', 'episode-meta', item.year)); if (item.description) card.appendChild(element('span', 'episode-description', item.description));
      rail.appendChild(card); updateEpisodeProgress(card, section.positions[item.id]);
    }); spacer(Math.max(0, items.length - section.start - 12));
    if (!items.length) rail.appendChild(element('p', 'details-empty', t('No episodes found')));
    if (select || retainedIndex !== null) {
      var targetIndex = select ? index : retainedIndex, target = rail.querySelector('[data-episode-index="' + targetIndex + '"]');
      if (target) focus(target);
    }
    var pending = items.slice(section.start, section.start + 12).filter(function (item) { return !section.progressLoaded[item.id]; });
    if (!pending.length) return;
    var progressRevision = section.progressRevision;
    pending.forEach(function (item) { section.progressLoaded[item.id] = true; });
    query('media.progress', {items:pending,sourceId:section.record.sourceId}).then(function (data) {
      if (!detailsCurrent(section.record) || progressRevision !== section.progressRevision) return;
      Object.keys(data.positions || {}).forEach(function (id) { section.positions[id] = data.positions[id]; });
      var cards = rail.querySelectorAll('.episode-card');
      for (var i = 0; i < cards.length; i++) updateEpisodeProgress(cards[i], section.positions[items[cards[i].episodeIndex].id]);
    }).catch(function () {});
  }
  function updateEpisodeProgress(card, saved) {
    var old = card.querySelector('.episode-progress'); if (old) old.parentNode.removeChild(old); old = card.querySelector('.episode-position'); if (old) old.parentNode.removeChild(old);
    if (!saved || !(saved.position > 0)) return;
    var progress = element('span', 'episode-progress'), fill = element('span', 'episode-progress-fill'); fill.style.width = Math.min(100, saved.progress == null ? saved.duration > 0 ? saved.position * 100 / saved.duration : 0 : saved.progress * 100) + '%'; progress.appendChild(fill); card.appendChild(progress);
    card.appendChild(element('span', 'episode-position', saved.finished ? t('Watched') : t('Resume from {position}', {position:time(saved.position)})));
  }
  function startDetailsPlayback(record, item, mode) {
    if (!detailsCurrent(record) || suspendedDetails) return;
    while (dialogs.length && dialogs[dialogs.length - 1] !== record) closeDialog(false);
    suspendedDetails = {records:dialogs.splice(0),focus:document.activeElement,screen:view.screen,request:view.request,profileId:view.profile && view.profile.id,scroll:record.scroll.scrollTop,rails:record.seasons.map(function (season) { return {season:season,offset:season.rail.scrollLeft}; })};
    suspendedDetails.records.forEach(function (entry) { entry.node.hidden = true; });
    byId('modal-layer').hidden = true; document.body.classList.remove('dialog-open');
    playContent({item:item,sourceId:record.sourceId,resumeMode:mode});
  }
  function discardDetails() {
    if (!suspendedDetails) return;
    suspendedDetails.records.forEach(function (record) { record.closed = true; if (record.node.parentNode) record.node.parentNode.removeChild(record.node); }); suspendedDetails = null;
  }
  function restoreDetails() {
    if (!suspendedDetails) return false;
    var saved = suspendedDetails;
    if (saved.request !== view.request || saved.profileId !== (view.profile && view.profile.id)) { discardDetails(); return false; }
    // Player dialogs can still be settling when playback stops. Remove them
    // before replacing the stack so their nodes cannot outlive their records.
    while (dialogs.length) closeDialog(false);
    suspendedDetails = null; dialogs = saved.records;
    var record = dialogs[dialogs.length - 1]; record.node.hidden = false; byId('modal-layer').hidden = false; document.body.classList.add('dialog-open');
    focus(saved.focus); record.scroll.scrollTop = saved.scroll; saved.rails.forEach(function (entry) { entry.season.rail.scrollLeft = entry.offset; });
    record.seasons.forEach(function (season) { season.progressRevision++; season.progressLoaded = Object.create(null); if (season.items && !season.rail.hidden) renderEpisodeWindow(season, season.cursor, false); });
    updateSeriesProgress(record);
    record.scroll.scrollTop = saved.scroll; saved.rails.forEach(function (entry) { entry.season.rail.scrollLeft = entry.offset; }); return true;
  }
  function moveDetails(key, active) {
    var record = dialogs.length && dialogs[dialogs.length - 1], section = active && active.detailsSeason;
    if (!record || !record.mediaDetails || !section || key < 37 || key > 40) return false;
    var seasons = record.seasons, seasonIndex = seasons.indexOf(section);
    if (active.episodeIndex != null) {
      if (key === 37 || key === 39) {
        var next = Math.max(0, Math.min(section.items.length - 1, active.episodeIndex + (key === 37 ? -1 : 1)));
        section.cursor = next; var target = section.rail.querySelector('[data-episode-index="' + next + '"]'); if (target) focus(target); else renderEpisodeWindow(section, next, true); return true;
      }
      if (key === 38) { focus(section.header); return true; }
      var info = record.content.querySelector('.details-information');
      var footer = record.content.querySelector('.details-footer');
      focus((info && info.querySelector('[data-nav]')) || record.content.querySelector('.details-attribution a') ||
        (footer && footer.querySelector('button')) || record.close);
      return true;
    } else {
      if (key === 37 || key === 39) {
        var adjacent = seasons[seasonIndex + (key === 37 ? -1 : 1)];
        if (adjacent) focus(adjacent.header);
        return true;
      }
      if (key === 40 && record.activeSeason === section && (section.loading || section.items && section.items.length)) {
        record.seasonChosen = true;
        if (section.loading) section.enterRail = true;
        else renderEpisodeWindow(section, section.cursor, true);
        return true;
      }
    }
    return false;
  }
  function showChildren(parent, sourceId) {
    if (dialogs.length && dialogs[dialogs.length - 1].mediaDetails) {
      var details = dialogs[dialogs.length - 1]; focus((details.activeSeason || details.seasons[0] || {}).header || details.close); return Promise.resolve();
    }
    var owner = dialogs.length ? dialogs[dialogs.length - 1] : null, request = view.request, screen = view.screen, player = view.player, playbackRequest = view.playbackRequest;
    var key = JSON.stringify([sourceId, parent.kind, parent.id]);
    if (childrenStart && childrenStart.key === key && childrenStart.current()) return childrenStart.promise;
    var start = { key: key }; childrenStart = start;
    function current() { return childrenStart === start && request === view.request && screen === view.screen && player === view.player && playbackRequest === view.playbackRequest && owner === (dialogs.length ? dialogs[dialogs.length - 1] : null); }
    start.current = current;
    start.promise = query('media.children', { item: parent }).then(function (data) {
      if (!current()) return;
      var items = array(data), record = dialog(parent.title), list = element('div', 'dialog-list'), page = 0;
      record.body.appendChild(list);
      function render() {
        clear(list); items.slice(page * pageSize, (page + 1) * pageSize).forEach(function (item) {
          list.appendChild(button((item.episodeNumber ? item.episodeNumber + '. ' : '') + item.title, 'button', function () {
            if (item.kind === 'season' || item.kind === 'series') showChildren(item, sourceId);
            else { view.episodes = { parent: parent, sourceId: sourceId }; chooseResume(item, sourceId); }
          }));
        });
        if (!items.length) list.appendChild(element('p', 'muted', t("No episodes found")));
        previous.disabled = page === 0; next.disabled = (page + 1) * pageSize >= items.length;
        focus(list.querySelector('button') || record.actions.lastChild);
      }
      var previous = dialogButton(record, t("Previous"), function () { page--; render(); });
      var next = dialogButton(record, t("Next"), function () { page++; render(); });
      previous.hidden = next.hidden = items.length <= pageSize;
      dialogButton(record, t("Back"), function () { closeDialog(true); }); render();
    }).catch(function (error) { if (current()) report(error); }).then(function () { if (childrenStart === start) childrenStart = null; });
    return start.promise;
  }
  function chooseResume(item, sourceId, details, direct) {
    var request = view.request, parent = dialogs[dialogs.length - 1], args = { item: item, sourceId: sourceId };
    function current() { return request === view.request && dialogs[dialogs.length - 1] === parent && (!details || detailsCurrent(details)); }
    function start(mode) {
      if (!current()) return;
      if (details) startDetailsPlayback(details, item, mode);
      else { closeAllDialogs(); playContent({ item: item, sourceId: sourceId, resumeMode: mode }); }
    }
    var ready = cap('resume') ? query('resume.get', args) : Promise.resolve({ allowed: false, position: 0 });
    return ready.then(function (resume) {
      if (!current()) return;
      if (!(resume.position > 0)) start('beginning');
      else if (resume.allowed === true && direct) start('resume');
      else if (resume.allowed === true) {
        optionDialog(t("Continue watching?"), [{ value: 'resume', label: t('Resume from {position}', { position: time(resume.position) }) }, { value: 'beginning', label: t("From start") }], 'resume', function (mode) {
          window.setTimeout(function () { start(mode); }, 0);
        });
      } else return query('settings.get').catch(function () { return {}; }).then(function (settings) {
        if (current()) resumeSupporterDialog(item, resume, settings.supporterUrl, function () {
          return query('settings.get', {refreshSupporter:true}).then(function (updated) {
            return updated.autoSyncAllowed === true ? query('resume.get', args) : null;
          });
        }, start);
      });
    }).catch(function (error) { if (current()) report(error); });
  }
  function toggleFavorite(args, record) {
    return query('favorites.toggle', args).then(function (data) {
      var label = data.favorite ? t("Added to favorites.") : t("Removed from favorites."); if (record) text(record.error, label); else status(label);
      if (view.player) text(byId('player-favorite'), data.favorite ? t("♥ Favorites") : t("♡ Favorites"));
      if (view.screen === 'media' && view.mediaKind === 'favorites') query('favorites.list').then(function (rows) { view.favorites = array(rows); renderFavoriteItems(); }).catch(report);
    }).catch(function (error) { return favoriteError(error, record); });
  }
  function favoriteError(error, record, onAllowed) {
    if (error && error.code === 'favorite_supporter_required') {
      var request = view.request;
      return query('settings.get').then(function (data) {
        if (request === view.request && (!record || !record.closed)) supporterDialog(data.supporterUrl, onAllowed, 'favorites');
      }).catch(report);
    }
    if (record) text(record.error, message(error, t('Could not update favorites.'))); else report(error);
  }
  function showGuide() {
    var active = document.activeElement, value = active && active.getAttribute && (active.getAttribute('data-live-index') || active.getAttribute('data-guide-index'));
    if (value !== null && value !== undefined) view.liveFocusIndex = Math.max(0, Number(value) || 0);
    var index = Math.max(0, Math.min(view.liveFocusIndex || 0, Math.max(0, view.filtered.length - 1)));
    view.guideVisible = !usesLiveGuide();
    if (usesLiveGuide()) {
      byId('guide-grid').scrollTop = index * guideRowHeight;
      view.guideStartIndex = Math.max(0, Math.min(Math.max(0, view.filtered.length - guideWindowSize), index - 6));
      syncLiveGuide();
      var guideRow = guideRenderState && guideRenderState.records[String(view.filtered[index] && view.filtered[index].id)];
      focus(guideRow && guideRow.row.firstChild || firstLiveChannel() || byId('show-guide'));
    } else {
      view.page = Math.floor(index / livePageSize);
      renderChannels();
      focus(byId('channel-row-' + index) || firstLiveChannel() || byId('show-guide'));
      loadNowNext(view.filtered.slice(view.page * livePageSize, (view.page + 1) * livePageSize));
    }
  }
  function syncLiveGuide() {
    var visible = usesLiveGuide(); byId('guide-panel').hidden = !visible; byId('channel-panel').hidden = visible;
    text(byId('show-guide'), t(visible ? 'Channel list' : 'TV guide')); byId('show-guide').setAttribute('aria-pressed', visible ? 'true' : 'false');
    if (visible && view.screen === 'catalog') {
      clear(byId('channel-list'));
      if (!view.guideFrom) view.guideFrom = Date.now() - Date.now() % 1800000;
      fetchGuide();
    } else {
      ++view.guideRequest;
      var rows = byId('guide-rows');
      if (rows) { clear(rows); guideRenderState = null; }
    }
  }
  function guideWindowChannels() {
    var grid = byId('guide-grid'), firstVisible = Math.floor(grid.scrollTop / guideRowHeight);
    var visibleCount = Math.max(1, Math.ceil(grid.clientHeight / guideRowHeight)), start = view.guideStartIndex;
    if (firstVisible < start + 2 && start > 0 || firstVisible + visibleCount > start + guideWindowSize - 2) {
      view.guideStartIndex = Math.max(0, Math.min(Math.max(0, view.filtered.length - guideWindowSize), firstVisible - 6));
    }
    return view.filtered.slice(view.guideStartIndex, view.guideStartIndex + guideWindowSize);
  }
  function rememberGuideProgrammes(channels, programmes) {
    var grouped = groupGuideProgrammes(programmes);
    channels.forEach(function (channel) {
      var key = channel.id, old = view.guideDataOrder.indexOf(key);
      if (old >= 0) view.guideDataOrder.splice(old, 1);
      view.guideDataOrder.push(key); view.guideData[key] = grouped[key] || [];
    });
    while (view.guideDataOrder.length > 240) delete view.guideData[view.guideDataOrder.shift()];
  }
  function setGuideFeedback(stage, value) {
    var row = byId('guide-feedback-row'), node = byId('guide-feedback'), retry = byId('guide-retry');
    text(node, value ? t(value) : ''); node.hidden = !value; row.hidden = !value;
    retry.hidden = stage !== 'error';
  }
  function guideHasInfo(channels) {
    for (var i = 0; i < channels.length; i++) {
      var id = channels[i].id, data = view.guideData[id], nowNext = view.nowNext[id];
      if (data && data.length || nowNext && (nowNext.now || nowNext.next)) return true;
    }
    return false;
  }
  function retryGuide() { return fetchGuide(true); }
  function groupGuideProgrammes(programmes) {
    var grouped = Object.create(null);
    programmes.forEach(function (programme) {
      var key = programme.channelId;
      if (!grouped[key]) grouped[key] = [];
      grouped[key].push(programme);
    });
    return grouped;
  }
  function onGuideScroll() {
    if (view.screen !== 'catalog' || !usesLiveGuide()) return;
    var row = Math.floor(byId('guide-grid').scrollTop / guideRowHeight);
    if (row === view.guideScrollRow) return;
    view.guideScrollRow = row;
    if (!guidePaintScheduled) {
      guidePaintScheduled = true;
      var paint = function () {
        guidePaintScheduled = false;
        if (view.screen !== 'catalog' || !usesLiveGuide()) return;
        var previousStart = view.guideStartIndex, channels = guideWindowChannels();
        if (previousStart !== view.guideStartIndex) renderGuide(channels, view.guideFrom, view.guideFrom + 2 * 3600000);
      };
      if (window.requestAnimationFrame) window.requestAnimationFrame(paint); else window.setTimeout(paint, 16);
    }
    window.clearTimeout(guideScrollTimer);
    guideScrollTimer = window.setTimeout(function () { guideScrollTimer = null; fetchGuide(); }, 180);
  }
  function fetchGuide(forceRefresh) {
    if (view.screen !== 'catalog' || !usesLiveGuide()) return Promise.resolve();
    var source = view.source, selected = guideWindowChannels(), from = view.guideFrom, to = from + 2 * 3600000;
    var range = JSON.stringify([view.request, source && source.id, from, to]);
    if (range !== view.guideDataRange) { view.guideDataRange = range; view.guideData = Object.create(null); view.guideDataOrder = []; }
    renderGuide(selected, from, to);
    // Fetch programmes for visible rows only; DOM overscan must not trigger
    // per-channel provider requests for forty off-screen guide rows.
    var firstVisible = Math.floor(byId('guide-grid').scrollTop / guideRowHeight);
    var visibleCount = Math.max(1, Math.min(12, Math.ceil(byId('guide-grid').clientHeight / guideRowHeight) + 1));
    var visibleChannels = view.filtered.slice(firstVisible, firstVisible + visibleCount);
    selected = visibleChannels;
    if (!selected.length) {
      ++view.guideRequest; setGuideFeedback('empty', '');
      text(byId('guide-empty'), t('No channels match.')); byId('guide-empty').hidden = false;
      return Promise.resolve();
    }
    if (!forceRefresh) selected = selected.filter(function (channel) { return !Object.prototype.hasOwnProperty.call(view.guideData, channel.id); });
    if (!selected.length) {
      var cachedInfo = guideHasInfo(visibleChannels);
      setGuideFeedback(cachedInfo ? 'ready' : 'empty', cachedInfo ? '' : 'No programme information for these channels.');
      return Promise.resolve();
    }
    var key = JSON.stringify([view.request, source && source.id, selected.map(function (channel) { return channel.id; }), from, to]);
    if (guideStart && guideStart.key === key && guideStart.request === view.guideRequest) return guideStart.promise;
    var request = ++view.guideRequest, start = { key: key, request: request }; guideStart = start;
    setGuideFeedback('pending', 'Loading guide…');
    start.promise = query('guide', { channels: selected, from: new Date(from).toISOString(), to: new Date(to).toISOString() }).then(function (data) {
      if (request !== view.guideRequest || source !== view.source || view.screen !== 'catalog' || !usesLiveGuide()) return;
      var programmes = array(data.programmes); rememberGuideProgrammes(selected, programmes);
      view.nowNext = Object.assign({}, view.nowNext);
      selected.forEach(function (channel) { delete view.nowNext[channel.id]; });
      Object.assign(view.nowNext, data.nowNext || {});
      renderGuide(guideWindowChannels(), from, to); renderNowNext();
      var hasInfo = guideHasInfo(selected);
      setGuideFeedback(hasInfo ? 'ready' : 'empty', hasInfo ? '' : 'No programme information for these channels.');
    }).catch(function () {
      if (request === view.guideRequest && view.screen === 'catalog' && usesLiveGuide()) setGuideFeedback('error', 'Could not load TV guide.');
    }).then(function () { if (guideStart === start) guideStart = null; });
    return start.promise;
  }
  function renderGuide(channels, from, to) {
    var grid = byId('guide-grid'), active = document.activeElement, retained = grid.contains(active) && active.getAttribute('data-channel-id'), retainedStart = retained && active.getAttribute('data-programme-start');
    var rows = byId('guide-rows'); if (!rows) { rows = element('div', 'guide-rows'); rows.id = 'guide-rows'; grid.appendChild(rows); }
    var height = view.filtered.length * guideRowHeight + 'px';
    if (rows.style.height !== height) rows.style.height = height;
    var owner = JSON.stringify([view.request, view.source && view.source.id, view.guideFilter, from, to, uiLanguage]);
    if (!guideRenderState || guideRenderState.rows !== rows || guideRenderState.owner !== owner) {
      clear(rows); clear(byId('guide-times'));
      guideRenderState = { owner: owner, rows: rows, records: Object.create(null) };
      text(byId('guide-date'), new Date(from).toLocaleDateString(uiLanguage) + ' · ' + clock(from) + ' – ' + clock(to));
      var ticks = element('div', 'guide-row guide-time-row'); ticks.appendChild(element('div', 'guide-channel')); var header = element('div', 'guide-timeline');
      for (var tickTime = from; tickTime < to; tickTime += 1800000) { var tick = element('span', 'guide-tick', clock(tickTime)); tick.style.left = (tickTime - from) / (to - from) * 100 + '%'; header.appendChild(tick); }
      ticks.appendChild(header); byId('guide-times').appendChild(ticks);
    }
    var records = Object.create(null), now = Date.now(), wanted = Object.create(null);
    if (guideClockTimer === null) {
      guideClockTimer = window.setTimeout(function () {
        guideClockTimer = null;
        if (view.screen !== 'catalog' || !usesLiveGuide() || !view.guideFrom) return;
        renderGuide(guideWindowChannels(), view.guideFrom, view.guideFrom + 2 * 3600000);
      }, 60000 - now % 60000);
    }
    var playingId = view.preview && view.channel ? String(view.channel.id) : null;
    var nowLeft = now >= from && now < to ? Math.floor((now - from) / (to - from) * 10000) / 100 + '%' : null;
    channels.forEach(function (channel) { wanted[String(channel.id)] = true; });
    // Remove departing rows first. Moving a retained ancestor with insertBefore
    // blurs its focused button on Chromium, even though that node stays mounted.
    Object.keys(guideRenderState.records).forEach(function (key) {
      var old = guideRenderState.records[key]; if (!wanted[key] && old.row.parentNode === rows) rows.removeChild(old.row);
    });
    channels.forEach(function (channel, index) {
      var key = String(channel.id), channelIndex = view.guideStartIndex + index, matches = view.guideData[key] || [];
      var record = guideRenderState.records[key];
      if (!record || record.channel !== channel || record.index !== channelIndex || !sameGuideProgrammes(record.programmes, matches)) {
        if (record && record.row.parentNode === rows) rows.removeChild(record.row);
        record = createGuideRow(channel, channelIndex, matches, from, to);
      }
      records[key] = record;
      var label = record.row.firstChild, playing = key === playingId;
      if (label.classList.contains('is-playing') !== playing) label.classList.toggle('is-playing', playing);
      record.programmeNodes.forEach(function (entry) {
        var current = entry.start <= now && entry.end > now;
        if (entry.current !== current) entry.node.classList.toggle('is-current', entry.current = current);
      });
      if (nowLeft !== null) {
        if (!record.line) { record.line = element('span', 'guide-now-line'); record.timeline.appendChild(record.line); }
        if (record.line.style.left !== nowLeft) record.line.style.left = nowLeft;
      } else if (record.line) { record.timeline.removeChild(record.line); record.line = null; }
      if (rows.children[index] !== record.row) rows.insertBefore(record.row, rows.children[index] || null);
    }); text(byId('guide-empty'), t('No channels match.')); byId('guide-empty').hidden = !!view.filtered.length;
    guideRenderState.records = records;
    if (retained && (!grid.contains(active) || document.activeElement !== active)) {
      var candidates = grid.querySelectorAll('[data-channel-id]'), target = null;
      for (var i = 0; i < candidates.length; i++) if (candidates[i].getAttribute('data-channel-id') === retained) {
        if (!target || retainedStart && candidates[i].getAttribute('data-programme-start') === retainedStart) target = candidates[i];
      }
      if (!target) target = grid.querySelector('.guide-channel[data-guide-index="' + Math.floor(grid.scrollTop / guideRowHeight) + '"]');
      focus(target);
    }
  }
  function sameGuideProgrammes(previous, current) {
    if (previous === current) return true;
    if (previous.length !== current.length) return false;
    for (var i = 0; i < previous.length; i++) if (previous[i] !== current[i]) return false;
    return true;
  }
  function createGuideRow(channel, index, programmes, from, to) {
    var row = element('div', 'guide-row'), timeline = element('div', 'guide-timeline'), programmeNodes = [];
    row.style.top = index * guideRowHeight + 'px';
    var channelButton = button('', 'guide-channel', function () { activateChannel(channel); }); channelButton.setAttribute('data-channel-id', channel.id);
    channelButton.setAttribute('data-guide-index', String(index));
    channelButton.appendChild(element('span', 'channel-number', channel.number || index + 1));
    if (channel.logo) image(channel.logo, 'guide-channel-logo', channelButton);
    channelButton.appendChild(element('span', 'guide-channel-name', channel.name)); row.appendChild(channelButton);
    programmes.forEach(function (p) {
      var start = Date.parse(p.start), end = Date.parse(p.stop); if (!(end > from && start < to)) return;
      var node = button('', 'guide-programme' + (p.canCatchup ? ' is-catchup' : ''), function () { if (start <= Date.now() && end > Date.now()) activateChannel(channel); else showProgramme(p, channel); });
      var label = element('span', 'guide-programme-label');
      label.appendChild(element('span', 'guide-programme-time', clock(p.start)));
      label.appendChild(element('span', 'guide-programme-title', p.title)); node.appendChild(label);
      node.setAttribute('data-channel-id', channel.id); node.setAttribute('data-programme-start', p.start); node.setAttribute('data-guide-index', String(index));
      node.style.left = (Math.max(start, from) - from) / (to - from) * 100 + '%'; node.style.width = (Math.min(end, to) - Math.max(start, from)) / (to - from) * 100 + '%'; timeline.appendChild(node);
      programmeNodes.push({ node: node, start: start, end: end });
    });
    if (!programmeNodes.length) {
      var empty = button('', 'guide-programme is-empty', function () { activateChannel(channel); });
      empty.appendChild(element('span', 'guide-programme-label', t('No programme information')));
      empty.setAttribute('data-channel-id', channel.id); empty.setAttribute('data-guide-index', String(index)); timeline.appendChild(empty);
    }
    row.appendChild(timeline);
    return { channel: channel, index: index, programmes: programmes, row: row, timeline: timeline, programmeNodes: programmeNodes, line: null };
  }
  function showProgramme(programme, channel) {
    var record = dialog(programme.title); record.body.appendChild(element('p', 'details-meta', channel.name + ' · ' + clock(programme.start) + ' – ' + clock(programme.stop)));
    record.body.appendChild(element('p', 'details-description', programme.description || ''));
    if (programme.canCatchup) dialogButton(record, t("Watch catch-up"), function () { closeAllDialogs(); playContent({ channel: channel, programme: programme, sourceId: view.source.id }); }, true);
    dialogButton(record, t("Play live"), function () { closeAllDialogs(); playContent({ channel: channel, sourceId: view.source.id }); }, !programme.canCatchup);
    if (cap('recording')) {
      var start = Date.parse(programme.start), stop = Date.parse(programme.stop), now = Date.now();
      if (isFinite(start) && isFinite(stop) && stop > now) {
        if (start <= now && !view.recordingActive) dialogButton(record, t('Record this programme'), function () { startRecording(channel, programme.title, record); });
        else {
          dialogButton(record, t('Schedule recording'), function () { scheduleProgramme(channel, programme, false, record); });
          record.body.appendChild(element('p', 'muted', t('Weekly repeats require Supporter.')));
          dialogButton(record, t('Repeat weekly'), function () { scheduleProgramme(channel, programme, true, record); });
        }
      }
    }
    if (cap('favorites')) dialogButton(record, t("♡ Favorite channel"), function () { toggleFavorite({ channel: channel, sourceId: view.source.id }, record); });
    dialogButton(record, t("Back"), function () { closeDialog(true); }); focus(record.actions.firstChild);
  }
  function refreshParental() { return query('parental.get').then(function (data) { view.parental = data; updateLockButtons(); return data; }); }
  function updateLockButtons() {
    var enabled = !!(view.parental && view.parental.enabled);
    byId('live-lock-category').hidden = !enabled || view.category === null;
    byId('live-lock-channel').hidden = !enabled || !view.channel;
    byId('media-lock-category').hidden = !enabled || view.mediaCategory === null || view.mediaKind === 'favorites';
  }
  function parentalToggle(type, id, kind, record) {
    return query('parental.toggle', { type: type, id: id, kind: kind, sourceId: view.source.id }).then(function () {
      if (record) text(record.error, t("Protection updated.")); else status(t("Protection updated."));
    }).catch(function (error) { if (record) text(record.error, message(error, t("Could not update protection."))); else report(error); });
  }
  function parentalForm() {
    var current = editorContext(), read = view.settingsRead;
    refreshParental().then(function (data) {
      if (!current() || view.settingsRead !== read) return;
      var record = dialog(t("Parental controls")), lockSettings = !!data.lockSettings;
      record.body.appendChild(element('p', 'muted', data.enabled ? t("Protection is enabled. Enter the current PIN to make changes.") : t("Set a four-digit PIN to protect selected channels and categories.")));
      var input = pinInput(record.body, t("New PIN"));
      var protect = button('', 'setting-row', function () { lockSettings = !lockSettings; showProtectionChoice(); });
      function showProtectionChoice() {
        text(protect, t("Protect settings: {value}", { value: lockSettings ? t("Yes") : t("No") }));
        protect.setAttribute('aria-pressed', lockSettings ? 'true' : 'false');
      }
      showProtectionChoice(); record.body.appendChild(protect);
      var save = dialogButton(record, t("Save PIN and settings protection"), function () {
        query('parental.setPin', { newPin: input.value, lockSettings: lockSettings }).then(function () { closeDialog(false, record); if (view.screen === 'settings') showSettings('parental'); }).catch(function (error) { text(record.error, message(error, t("Could not save parental controls."))); });
      }, true); save.disabled = true; input.addEventListener('input', function () { save.disabled = !input.value; });
      if (data.enabled) dialogButton(record, t("Disable parental controls"), function () { query('parental.setPin', { newPin: '' }).then(function () { closeDialog(false, record); if (view.screen === 'settings') showSettings('parental'); }).catch(function (error) { text(record.error, message(error, t("Could not disable parental controls."))); }); });
      dialogButton(record, t("Back"), function () { closeDialog(true); }); focus(input);
    }).catch(report);
  }
  function openSettings() {
    if (view.setupLoad && view.setupLoad.reloading) return;
    view.settingsOrigin = {screen:view.screen, trigger:byId('show-settings')};
    view.settingsAdvanced = false;
    view.settingsLastRow = null;
    showSettings();
  }
  function leaveSettings() {
    var origin = view.settingsOrigin;
    view.settingsOrigin = null;
    if (origin && origin.screen === 'sources') showScreen('sources', false);
    else if (view.source) showHome();
    else showSources();
    if (origin) focus(origin.trigger);
  }
  function openProfiles(fromSettings) {
    if (view.setupLoad && view.setupLoad.reloading) return;
    var screen = view.screen, request = view.request;
    query('profiles.list').then(function (data) {
      if (view.screen !== screen || view.request !== request) return;
      view.profiles = array(data.profiles); view.profile = data.profile;
      view.settingsProfiles = fromSettings === true;
      showProfiles();
    }).catch(report);
  }
  function showSettings(preferred) {
    showScreen('settings', byId('settings-back'));
    byId('settings-view').setAttribute('aria-hidden', 'false');
    var request = view.request, read = view.settingsRead = (view.settingsRead || 0) + 1;
    clear(byId('settings-list')); text(byId('settings-profile'), view.profile ? view.profile.name : ''); status(t("Loading settings…"));
    function current() { return view.screen === 'settings' && request === view.request && read === view.settingsRead; }
    Promise.all([query('settings.get', {includeSupporter:true}), refreshParental()]).then(function (data) {
      if (!current()) return;
      renderSettings(data[0], preferred); status('');
    }).catch(function (error) { if (current()) report(error); });
  }
  function settingRow(parent, key, icon, label, value, action) {
    var row = button('', 'setting-row', action), mark = element('span', 'setting-icon', icon);
    row.setAttribute('data-setting-key', key); mark.setAttribute('aria-hidden', 'true');
    row.setAttribute('aria-label', label + (value ? ' · ' + value : ''));
    row.appendChild(mark); row.appendChild(element('span', 'setting-label', label));
    if (value) row.appendChild(element('span', 'setting-value', value));
    var arrow = element('span', 'setting-arrow');
    arrow.setAttribute('aria-hidden', 'true'); row.appendChild(arrow);
    parent.appendChild(row); return row;
  }
  function settingsGroup(parent, title) {
    var group = element('section', 'settings-group');
    group.appendChild(element('h2', '', t(title))); parent.appendChild(group); return group;
  }
  function focusSetting(key) {
    var rows = Array.prototype.filter.call(byId('settings-list').querySelectorAll('[data-setting-key]'), visible);
    var preferred = rows.filter(function (row) { return row.getAttribute('data-setting-key') === key; })[0];
    var target = preferred || rows[0] || byId('settings-back');
    if (dialogs.length) dialogs[0].focus = target; else focus(target);
  }
  function renderSettings(data, preferred) {
    view.settings = data.settings || {};
    var parent = byId('settings-list'); clear(parent);
    var channels = settingsGroup(parent, 'Channels & EPG');
    var source = view.source;
    if (source) {
      settingRow(channels, 'source', '▣', t('Source settings'), sourceName(source), function () { sourceTools(source); });
      if (cap('guide')) settingRow(channels, 'epg', '▤', t('EPG mapping'), null, function () { openEpgMapping(source); });
    }
    settingRow(channels, 'parental', '◈', t('Parental controls'), view.parental && view.parental.enabled ? t('On') : t('Off'), parentalForm);
    if (view.parental && view.parental.enabled) settingRow(channels, 'protected', '◈', t(view.parental.unlocked ? 'Hide protected content' : 'Show protected content'), null, function () {
      var request = view.request, read = view.settingsRead;
      query(view.parental.unlocked ? 'parental.lock' : 'parental.unlock').then(function () {
        return refreshBootstrap();
      }).then(function () { return refreshParental(); }).then(function () {
        if (view.source) return query('organization.get', {sourceId:view.source.id}).then(applyEditedCatalog);
      }).then(function () { if (view.screen === 'settings' && request === view.request && read === view.settingsRead) showSettings('protected'); }).catch(report);
    });
    var profiles = settingsGroup(parent, 'Profiles & data');
    var fields = array(data.fields).filter(function (field) { return field.type === 'select' && Array.isArray(field.options); });
    var autoSync = fields.filter(function (field) { return field.key === 'autoCloudSync'; })[0];
    fields = fields.filter(function (field) { return field.key !== 'autoCloudSync'; });
    var selectedLanguage = (view.languages.length ? view.languages : JSON.parse(core.appLanguages())).filter(function (row) { return row.code === view.languageCode; })[0];
    settingRow(profiles, 'language', '◎', t('Language'), selectedLanguage ? selectedLanguage.name : view.languageCode, function () { showLanguage(true); });
    if (cap('profiles')) settingRow(profiles, 'profiles', '○', t('Profiles'), null, function () { openProfiles(true); });
    if (cap('pairing')) {
      var pairing = settingRow(profiles, 'cloud', '⇅', t('TVBro account'), null, function () { showPairing(false, 'settings'); });
      pairing.id = 'settings-pairing';
      if (autoSync && data.autoSyncAllowed) addSettingField(profiles, autoSync);
      else if (autoSync) settingRow(profiles, autoSync.key, '⇅', t('Automatic sync'), 'TVBro Premium', function () {
        supporterDialog(data.supporterUrl, function (updated) { renderSettings(updated, 'autoCloudSync'); });
      });
    }
    if (cap('backupExport')) settingRow(profiles, 'backup-export', '↑', t('Export encrypted backup'), null, function () { backupFlow(true); });
    if (cap('backupImport')) settingRow(profiles, 'backup-import', '↓', t('Import encrypted backup'), null, function () { backupFlow(false); });
    settingRow(settingsGroup(parent, 'Help & information'), 'help', '?', t('Help & connection'), null, connectionHelp);
    if (fields.length) {
      var advanced = settingRow(parent, 'advanced', '⚙', t('Advanced settings'), null, function () {
        view.settingsAdvanced = !view.settingsAdvanced; renderSettings(data, 'advanced');
      });
      advanced.setAttribute('aria-expanded', view.settingsAdvanced ? 'true' : 'false');
    }
    if (view.settingsAdvanced) fields.forEach(function (field) { addSettingField(parent, field); });
    focusSetting(preferred);

    function addSettingField(group, field) {
      var choices = field.options.map(function (option) {
        var labels = { auto: 'Auto', always: 'Always', off: 'Never' };
        var optionLabel = field.key === 'profilePickerStartup' ? t(labels[option.value] || option.label) : uiLabel(option.label);
        return { value: option.value, label: optionLabel };
      });
      var current = view.settings[field.key], selected = choices.filter(function (option) { return option.value === current; })[0];
      var label = field.key === 'autoCloudSync' ? t('Automatic sync') : uiLabel(field.label);
      settingRow(group, field.key, '·', label, selected ? selected.label : t('Default'), function () {
        var read = view.settingsRead;
        optionDialog(label, choices, current, function (value) {
          var settings = {}; settings[field.key] = value;
          return query('settings.set', {settings:settings}).then(function (updated) {
            if (view.screen === 'settings' && read === view.settingsRead) renderSettings(Object.assign({}, data, updated), field.key);
          });
        });
      });
    }
  }
  function supporterQr(purchaseUrl, existing) {
    var purchase = element('div');
    purchase.appendChild(element('p', '', t(existing ? 'Assign a place to this device in the panel, then refresh access.'
      : 'Scan to open the TVBro Premium plans. After purchase, assign a place to this TV under Devices and refresh access here.')));
    var qrData;
    try { qrData = core.pairingQrDataUri(purchaseUrl); } catch (_) {}
    if (qrData) {
      var qr = element('img', 'pairing-qr supporter-qr');
      qr.alt = t(existing ? 'Account panel QR code' : 'TVBro Premium QR code'); qr.src = qrData; purchase.appendChild(qr);
    }
    purchase.appendChild(element('p', 'muted supporter-purchase-url', purchaseUrl));
    return purchase;
  }
  function readTrialOffer() {
    var request = ++view.trialRequest, tile = byId('home-trial');
    function current() { return request === view.trialRequest && view.screen === 'home' && !view.player; }
    function updateTile(available) {
      tile.hidden = !available;
      if (!available && document.activeElement === tile) focus(byId('home-live'));
    }
    return query('supporter.trial', {language:uiLanguage}).then(function (offer) {
      if (!current()) return null;
      updateTile(!!offer.url);
      return offer;
    }, function (error) {
      if (current()) updateTile(false);
      throw error;
    });
  }
  function refreshHomeTrial(manual) {
    if (!cap('supporterTrial') || view.screen !== 'home' || view.busy || view.player || document.hidden || dialogs.length) return;
    return readTrialOffer().then(function (offer) {
      if (!offer || !offer.url || view.busy || document.hidden || dialogs.length || !manual && (offer.shown || view.trialShown)) return;
      showTrialDialog(offer);
      if (!offer.shown && !view.trialShown) {
        view.trialShown = true;
        query('supporter.trialSeen').catch(function () {});
      }
    }).catch(function () {});
  }
  function stylePremiumDialog(record) {
    record.node.classList.add('premium-dialog');
    var close = button('×', 'button premium-close', function () { closeDialog(false, record); });
    close.setAttribute('aria-label', t('Close'));
    record.node.appendChild(close);
  }
  function renderPremiumPreview(record, initial) {
    stylePremiumDialog(record);
    var templates = byId('premium-preview-templates'), layout = element('div', 'premium-preview');
    var preview = element('div', 'premium-example'), choices = element('div', 'premium-benefits');
    choices.setAttribute('role', 'group'); choices.setAttribute('aria-label', t('Premium benefits'));
    var benefits = ['cloud'];
    if (cap('resume')) benefits.push('resume');
    if (cap('favorites')) benefits.push('favorites');
    benefits.push('support');
    var selected, timer, motion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)');
    var buttons = benefits.map(function (id, index) {
      var choice = button('', 'button premium-benefit', function () { select(index, true); });
      choice.appendChild(templates.querySelector('[data-premium-label="' + id + '"]').cloneNode(true));
      choices.appendChild(choice);
      return choice;
    });
    function select(index, manual) {
      selected = index;
      preview.setAttribute('aria-live', manual ? 'polite' : 'off');
      clear(preview);
      var example = templates.querySelector('[data-premium-example="' + benefits[index] + '"]').cloneNode(true);
      if (benefits[index] === 'resume') {
        text(example.querySelector('[data-premium-episode]'), t('Episode {number}', {number:3}));
        text(example.querySelector('[data-premium-resume]'), t('Resume from {position}', {position:'24:10'}));
      }
      preview.appendChild(example);
      buttons.forEach(function (choice, i) { choice.setAttribute('aria-pressed', i === index ? 'true' : 'false'); });
      resetTimer();
    }
    function resetTimer() {
      window.clearTimeout(timer);
      if (record.closed || record.node.hidden || document.hidden || motion && motion.matches) return;
      timer = window.setTimeout(function () {
        if (!motion || !motion.matches) select((selected + 1) % benefits.length, false);
      }, 5000);
    }
    record.resetPremiumCarousel = resetTimer;
    record.disposePremiumCarousel = function () {
      window.clearTimeout(timer);
      if (motion && motion.removeListener) motion.removeListener(resetTimer);
    };
    if (motion && motion.addListener) motion.addListener(resetTimer);
    layout.appendChild(preview); layout.appendChild(choices); record.body.appendChild(layout);
    select(Math.max(0, benefits.indexOf(initial)), false);
  }
  function trialTerms(offer) {
    var price;
    if (offer.annualNetMinor) {
      var amount = offer.annualNetMinor / 100;
      try { price = new Intl.NumberFormat(uiLanguage, {style:'currency', currency:'PLN'}).format(amount); }
      catch (_) { price = amount.toFixed(2) + ' PLN'; }
    }
    return price
      ? t('After 7 days, from {price} net per year for 5 devices.', {price:price})
      : t('After 7 days, the trial becomes a paid annual subscription.');
  }
  function showTrialDialog(offer, initial) {
    var record = dialog('TVBro Premium');
    record.homePremium = view.screen === 'home';
    if (record.homePremium) document.body.classList.add('home-premium-open');
    renderPremiumPreview(record, initial);
    record.node.insertBefore(element('p', 'premium-subtitle', t('7-day free trial')), record.body);
    record.body.appendChild(element('p', 'premium-terms', trialTerms(offer)));
    dialogButton(record, t('Not now'), function () { closeDialog(false, record); });
    focus(dialogButton(record, t('Start free trial'), function () { openTrialCheckout(offer, record); }, true));
  }
  function openTrialCheckout(offer, parent) {
    var record = dialog('TVBro Premium');
    record.homePremium = parent.homePremium;
    stylePremiumDialog(record);
    record.node.classList.add('premium-checkout');
    record.node.insertBefore(element('p', 'premium-subtitle', t('7-day free trial')), record.body);
    record.error.setAttribute('role', 'status');
    var layout = element('div', 'trial-checkout-layout'), summary = element('div', 'trial-checkout-summary');
    var activation = element('div', 'trial-activation'), qrData, browser, canOpen = cap('supporterTrialBrowser');
    summary.appendChild(element('h3', '', t('Complete in Stripe')));
    if (canOpen) summary.appendChild(element('p', 'trial-checkout-intro', t('Scan the code with your phone or open the payment page in a browser.')));
    summary.appendChild(element('p', 'premium-terms', trialTerms(offer)));
    summary.appendChild(element('p', 'premium-terms', t('Stripe shows the total including applicable tax before you confirm.')));
    summary.appendChild(element('p', 'premium-terms', t('Card required. The subscription renews automatically after the trial. Cancel before it ends to avoid being charged.')));
    if (canOpen) {
      browser = button(t('Open in browser'), 'button button-primary trial-browser', function () {
        if (record.launching) return;
        record.launching = true;
        text(record.error, '');
        query('supporter.trialOpen', {language:uiLanguage}).catch(function () {
          if (!record.closed) text(record.error, t('Could not open the browser. Scan the code or enter the address on your phone.'));
        }).then(function () { record.launching = false; });
      });
      record.trialBrowser = browser;
      summary.appendChild(browser);
    }
    activation.appendChild(element('h3', '', t('Scan with your phone')));
    try { qrData = core.pairingQrDataUri(offer.url); } catch (_) {}
    if (qrData) {
      var qr = element('img', 'trial-qr'); qr.src = qrData; qr.alt = t('TVBro Premium QR code'); activation.appendChild(qr);
    }
    activation.appendChild(element('p', 'trial-url', offer.url));
    activation.appendChild(element('p', '', t('Sign in with the account linked to this TV.') + ' ' + t('Enable TVBro Premium for this device in the panel under Devices.')));
    layout.appendChild(summary); layout.appendChild(activation); record.body.appendChild(layout);
    dialogButton(record, t('Back to the offer'), function () { closeDialog(false, record); });
    var refresh = dialogButton(record, t('Refresh access'), function () {
      if (record.refreshing) return;
      record.refreshing = true;
      text(record.error, '');
      var access = view.screen === 'home' ? readTrialOffer() : query('supporter.trial', {language:uiLanguage});
      access.then(function (updated) {
        if (dialogs[dialogs.length - 1] !== record || !updated) return;
        if (updated.active || !updated.url) {
          closeDialog(false, record); closeDialog(false, parent);
          status(t(updated.active ? 'TVBro Premium is active on this device.' : updated.hasPlaces
            ? 'Enable TVBro Premium for this device in the panel under Devices.'
            : 'The free trial is currently unavailable.'));
        } else text(record.error, t('TVBro Premium is not active on this device yet.'));
      }).catch(function () {
        if (!record.closed) text(record.error, t('Could not check access. Check your connection and try again.'));
      }).then(function () { record.refreshing = false; });
    });
    focus(browser || refresh);
  }
  function openSupporterQr(purchaseUrl, existing) {
    var record = dialog(existing ? t('Manage existing access') : 'TVBro Premium');
    record.body.appendChild(supporterQr(existing ? purchaseUrl.replace(/\?billing=1$/, '') : purchaseUrl, existing));
    focus(dialogButton(record, t('Back'), function () { closeDialog(false, record); }));
  }
  function openPremiumPlans(record, purchaseUrl, initial) {
    if (!cap('supporterTrial')) { openSupporterQr(purchaseUrl); return; }
    if (record.openingOffer) return;
    record.openingOffer = true;
    text(record.error, t('Checking…'));
    query('supporter.trial', {language:uiLanguage}).catch(function () { return null; }).then(function (offer) {
      record.openingOffer = false;
      if (record.closed) return;
      text(record.error, '');
      if (dialogs[dialogs.length - 1] !== record) return;
      if (offer && offer.url) showTrialDialog(offer, initial);
      else if (offer && (offer.active || offer.hasPlaces)) openSupporterQr(purchaseUrl, true);
      else openSupporterQr(purchaseUrl);
    });
  }
  function resumeSupporterDialog(item, resume, purchaseUrl, refreshAccess, start) {
    var position = time(resume.position), record = dialog('TVBro Premium');
    record.node.classList.add('resume-supporter-dialog');
    record.error.setAttribute('role', 'status');
    renderPremiumPreview(record, 'resume');
    record.body.appendChild(element('p', '', t('Continue watching “{title}”.', {title:item.title})));
    if (resume.duration > 0) {
      var total = time(resume.duration), progress = element('progress', 'resume-supporter-progress');
      progress.max = resume.duration; progress.value = Math.min(resume.position, resume.duration);
      progress.setAttribute('aria-label', t('Saved position: {position} of {total}', {position:position,total:total}));
      record.body.appendChild(progress);
      var labels = element('p', 'resume-supporter-times muted');
      labels.setAttribute('aria-hidden', 'true');
      labels.appendChild(element('span', '', position)); labels.appendChild(element('span', '', total));
      record.body.appendChild(labels);
    }
    if (purchaseUrl) dialogButton(record, t('See offer'), function () { openPremiumPlans(record, purchaseUrl, 'resume'); }, true);
    var beginning = dialogButton(record, t('Watch from beginning'), function () { closeDialog(false, record); start('beginning'); });
    dialogButton(record, t('I already have access'), function () {
      var access = dialog(t('Check access'));
      access.body.appendChild(element('p', 'muted', t('If you activated TVBro Premium on this device, check access and return to playback.')));
      access.error.setAttribute('role', 'status');
      var refresh = dialogButton(access, t('Check access'), function () {
        if (access.saving) return;
        access.saving = true;
        text(access.error, t('Checking…'));
        refreshAccess().then(function (updated) {
          if (access.closed) return;
          if (dialogs[dialogs.length - 1] !== access) { text(access.error, ''); return; }
          if (updated && updated.allowed === true) {
            closeDialog(false, access); closeDialog(false, record); start(updated.position > 0 ? 'resume' : 'beginning');
          } else text(access.error, t('TVBro Premium is not active on this device yet.'));
        }).catch(function () {
          if (!access.closed) text(access.error, t('Could not refresh access. Try again.'));
        }).then(function () { access.saving = false; });
      }, true);
      if (purchaseUrl) dialogButton(access, t('Manage existing access'), function () { openSupporterQr(purchaseUrl, true); });
      dialogButton(access, t('Back to options'), function () { closeDialog(false, access); focus(beginning); });
      focus(refresh);
    });
    focus(beginning);
  }
  function supporterDialog(purchaseUrl, onAllowed, initial) {
    if (dialogs.some(function (open) { return open.supporter; })) return;
    var record = dialog('TVBro Premium');
    record.supporter = true;
    record.error.setAttribute('role', 'status');
    renderPremiumPreview(record, initial || 'cloud');
    if (purchaseUrl) dialogButton(record, t('See offer'), function () { openPremiumPlans(record, purchaseUrl, initial); }, true);
    dialogButton(record, t('Refresh access'), function () {
      if (record.saving) return;
      record.saving = true;
      query('settings.get', {refreshSupporter:true}).then(function (updated) {
        if (dialogs[dialogs.length - 1] !== record) return;
        if (updated.autoSyncAllowed) {
          closeDialog(false, record);
          if (onAllowed) onAllowed(updated);
        } else text(record.error, t('TVBro Premium is not active on this device yet.'));
      }).catch(function () {
        if (!record.closed) text(record.error, t('Could not refresh access. Try again.'));
      }).then(function () { record.saving = false; });
    });
    dialogButton(record, t('Back'), function () { closeDialog(false, record); });
    focus(record.actions.firstChild);
  }
  function connectionHelp() {
    var record = dialog(t('Help & connection'));
    record.body.appendChild(element('p', 'muted', t('TVBro sends provider requests directly from this TV.')));
    if (view.caps.requiresHttpsProvider === true) {
      record.body.appendChild(element('p', '', t('On Titan OS, this TV version requires HTTPS. HTTP provider and media addresses are blocked before a request or playback.')));
      record.body.appendChild(element('p', '', t('The provider must allow TVBro to connect from this app. Ask them to enable access for TVBro.')));
    } else record.body.appendChild(element('p', '', t('On native Samsung and LG apps, HTTP and required cookies or headers depend on the TV transport.')));
    record.body.appendChild(element('p', '', t('TVBro does not automatically rewrite provider URLs or use a generic proxy. Stalker relay is used only when explicitly configured.')));
    dialogButton(record, t('Done'), function () { closeDialog(false, record); }); focus(record.actions.firstChild);
  }
  function playerSettings() {
    var record = dialog(t("Playback settings")), list = element('div', 'dialog-list'); record.body.appendChild(list);
    if (cap('tracks')) {
      list.appendChild(button(t("Audio track"), 'button', function () { trackOptions('audio'); }));
      list.appendChild(button(t("Subtitles"), 'button', function () { trackOptions('subtitle'); }));
    }
    if (cap('rate') && !view.playingState.isLive) list.appendChild(button(t("Playback speed"), 'button', playbackRateOptions));
    if (cap('quality')) list.appendChild(button(t('Video quality'), 'button', playerQualityOptions));
    if (cap('aspect')) list.appendChild(button(t("Aspect ratio"), 'button', function () {
      var nativeMode = view.playingState.displayMode, selected = nativeMode === 'PLAYER_DISPLAY_MODE_FULL_SCREEN' ? 'fill' : nativeMode === 'PLAYER_DISPLAY_MODE_AUTO_ASPECT_RATIO' ? 'auto' : nativeMode === 'PLAYER_DISPLAY_MODE_LETTER_BOX' ? 'fit' : view.playingState.aspect;
      optionDialog(t("Aspect ratio"), (view.caps.aspectModes || []).map(function (mode) { return { value: mode.id, label: uiLabel(mode.label) }; }), selected, function (fit) { return query('player.aspect', { fit: fit }); });
    }));
    dialogButton(record, t("Back"), function () { closeDialog(true); }); focus(list.querySelector('button') || record.actions.firstChild);
  }
  function playbackRateOptions() {
    var fallback = array(view.caps.playbackRates).filter(function (rate) { return Number(rate) > 0 && isFinite(Number(rate)); });
    return query('player.rates').then(function (rows) {
      var rates = array(rows).map(Number).filter(function (rate) { return rate > 0 && isFinite(rate); });
      return rates.length ? rates : fallback;
    }, function () { return fallback; }).then(function (rates) {
      optionDialog(t('Playback speed'), rates.map(function (rate) { return {value:rate,label:rate + '×'}; }),
        view.playingState.speed || view.playingState.rate || 1,
        function (rate) { return query('player.rate', {rate:rate}); });
    }).catch(report);
  }
  function playerQualityOptions() {
    return query('player.quality.options').then(function (rows) {
      var options = array(rows).filter(function (row) { return row && row.value != null && row.label; })
        .map(function (row) { return {value:row.value,label:t(row.label)}; });
      var selected = view.playingState.quality || options.filter(function (row) { return row.value === 'auto'; }).map(function (row) { return row.value; })[0];
      optionDialog(t('Video quality'), options, selected, function (quality) { return query('player.quality.set', {quality:quality}); });
    }).catch(report);
  }
  function trackOptions(type) {
    query('player.tracks').then(function (tracks) {
      var rows = Array.isArray(tracks) ? tracks.filter(function (row) { return row.type === (type === 'audio' ? 'AUDIO' : 'TEXT'); }) : array(tracks[type]);
      var selected, options = rows.map(function (row) {
        var id = row.id == null ? row.index : row.id, extra = row.extraInfo || {};
        if (row.selected) selected = id;
        return { value: id, label: row.title || row.label || row.language || extra.language || extra.lang || extra.track_lang || String(id) };
      });
      if (!Array.isArray(tracks) && tracks.selected) selected = tracks.selected[type];
      if (type === 'subtitle') options.unshift({ value: 'off', label: t("Subtitles off") });
      optionDialog(type === 'audio' ? t("Audio track") : t("Subtitles"), options, selected, function (id) { return query('player.selectTrack', { type: type, id: id }); });
    }).catch(report);
  }
  function stopPairingWatch() { window.clearTimeout(pairingTimer); pairingTimer = null; }
  function schedulePairingWatch() {
    stopPairingWatch();
    if (view.screen !== 'pairing' || document.hidden || view.pairingPaired || !view.pairingCode && !view.pairingRetryAt) return;
    var request = view.pairingRequest, code = view.pairingCode;
    pairingTimer = window.setTimeout(function () {
      pairingTimer = null;
      if (request !== view.pairingRequest || view.screen !== 'pairing' || document.hidden || code !== view.pairingCode) return;
      if (view.pairingBusy || dialogs.length) { schedulePairingWatch(); return; }
      if (!code || view.pairingExpiresAt && Date.now() >= view.pairingExpiresAt) { pairingAction('start'); return; }
      query('pairing.status', { code: code }).then(function (claimed) {
        if (request !== view.pairingRequest || view.screen !== 'pairing' || document.hidden || code !== view.pairingCode) return;
        if (claimed === true) {
          renderPairing({ paired: true });
          if (view.pairingOnboarding) return chooseCloudProfile();
        }
      }).catch(function (error) {
        if (request !== view.pairingRequest || view.screen !== 'pairing' || code !== view.pairingCode) return;
        view.pairingRetryAt = Number(error.retryAt) || Date.now() + 5000;
      }).then(function () {
        if (request === view.pairingRequest && view.screen === 'pairing') schedulePairingWatch();
      });
    }, Math.max(3000, view.pairingRetryAt - Date.now()));
  }
  function showPairing(onboarding, returnScreen) {
    if (!cap('pairing')) return;
    stopPairingWatch();
    ++view.pairingRequest; view.pairingOnboarding = onboarding === true;
    view.pairingReturn = returnScreen || 'settings'; view.pairingReady = false;
    view.pairingPaired = false; view.pairingBusy = false; view.pairingDownloading = false;
    view.cloudProfile = null; view.pairingCode = null; view.pairingUrl = ''; view.pairingState = {};
    view.pairingExpiresAt = 0; view.pairingRetryAt = 0; view.pairingQrLink = ''; view.pairingQrData = ''; view.pairingStage = '';
    text(byId('pairing-title'), view.pairingOnboarding ? t("Download from cloud") : t("TVBro account"));
    text(byId('pairing-profile'), ''); showScreen('pairing'); pairingAction('get');
  }
  function chooseCloudProfile(transfer) {
    if (view.pairingBusy) return Promise.resolve();
    stopPairingWatch();
    var request = ++view.pairingRequest;
    view.pairingBusy = true; view.pairingStage = t('Loading cloud profiles…'); renderPairing(view.pairingState || {}); status(view.pairingStage);
    return afterLoadingPaint().then(function () {
      if (request !== view.pairingRequest || view.screen !== 'pairing') throw cancelled();
      return query('pairing.profiles');
    }).then(function (data) {
      if (request !== view.pairingRequest || view.screen !== 'pairing') return;
      view.pairingBusy = false; status(''); renderPairing(view.pairingState || {});
      var rows = array(data);
      function selectProfile(profile, record) {
        if (request !== view.pairingRequest || view.screen !== 'pairing') return;
        if (record) closeDialog(false, record);
        if (transfer) {
          var download = transfer === 'pull', name = {profile:profile.name};
          var description = download ? 'Download playlists, favorites and settings from “{profile}” to this device.'
            : 'This replaces the source list, metadata settings, and favorites of the selected profile ({profile}) with the ones on this device. Anything in that profile that isn\'t on this device will be removed.';
          confirmAction(t(download ? 'Download this profile?' : 'Push to panel?'), t(description, name), function () {
            if (request !== view.pairingRequest || view.screen !== 'pairing') throw cancelled();
            return query('pairing.' + transfer, {profileId:profile.id}).then(function (snapshot) {
              if (request !== view.pairingRequest || view.screen !== 'pairing') return;
              if (download) { view.source = null; applyBootstrap(snapshot); }
              text(byId('pairing-profile'), t(download ? 'Downloaded “{profile}” from the panel.' : 'Uploaded to “{profile}” in the panel.', name));
            });
          }, true);
          return;
        }
        view.cloudProfile = profile; view.pairingReady = false;
        text(byId('pairing-profile'), t('From panel: {profile}', { profile: profile.name })); renderPairing({ paired: true });
        return pairingAction('pull');
      }
      if (view.pairingOnboarding && rows.length === 1) return selectProfile(rows[0]);
      if (transfer) focus(byId('pairing-' + transfer));
      var record = dialog(t("Panel profiles"), false, function () { ++view.pairingRequest; }), list = element('div', 'dialog-list');
      if (view.pairingOnboarding && rows.length) {
        record.body.appendChild(element('p', 'muted', t('Choose a profile. Its playlists and settings will be downloaded automatically.')));
      }
      record.body.appendChild(list);
      rows.forEach(function (profile) { list.appendChild(button(profile.name + (profile.pinSet ? ' · PIN' : ''), 'button', function () { selectProfile(profile, record); })); });
      if (!rows.length) list.appendChild(element('p', 'muted', t("No account profiles yet. Create one in the panel, then refresh profiles.")));
      dialogButton(record, t("Back"), function () { closeDialog(true); }); focus(list.querySelector('button') || record.actions.firstChild);
    }).catch(function (error) {
      if (request !== view.pairingRequest || view.screen !== 'pairing') return;
      view.pairingBusy = false; renderPairing(view.pairingState || {}); report(error);
    });
  }
  function pairingAction(action) {
    if (view.pairingBusy) return Promise.resolve();
    if (action === 'pull' || action === 'push') {
      if (!view.pairingPaired) return Promise.resolve();
      if (!view.pairingOnboarding) return chooseCloudProfile(action);
      if (!view.cloudProfile) return chooseCloudProfile();
    }
    stopPairingWatch();
    var request = ++view.pairingRequest, onboarding = view.pairingOnboarding;
    view.pairingBusy = true; view.pairingDownloading = onboarding && action === 'pull';
    view.pairingStage = action === 'pull' ? t('Downloading your profile…') : action === 'start' ? t('Generating pairing code…') : t('Checking pairing…');
    renderPairing(view.pairingState || {});
    status(view.pairingStage);
    var ready = afterLoadingPaint().then(function () {
      if (request !== view.pairingRequest || view.screen !== 'pairing') throw cancelled();
      return onboarding && action === 'pull' ? query('pairing.download', { profileId: view.cloudProfile.id })
        : action === 'check' && view.pairingCode ? query('pairing.status', { code: view.pairingCode }).then(function (claimed) { return { paired: claimed === true }; }) : query('pairing.' + (action === 'check' ? 'get' : action));
    });
    return ready.then(function (data) {
      if (request !== view.pairingRequest || view.screen !== 'pairing') return;
      view.pairingBusy = false; view.pairingDownloading = false;
      view.pairingRetryAt = 0;
      if (action === 'get' && data && data.paired === false && !view.sources.length) {
        view.pairingOnboarding = onboarding = true;
        text(byId('pairing-title'), t("Download from cloud"));
      }
      if (onboarding && action === 'pull') {
        if (!data || data.onboardingReady !== true) throw new Error(t("Waiting for a playlist. Add a source in the panel or unlock its credentials, then refresh."));
        applyBootstrap(data); view.pairingReady = true;
      }
      status(''); renderPairing(data || {});
      if (onboarding && action === 'pull') return continuePairing();
      if (onboarding && view.pairingPaired && !view.cloudProfile) return chooseCloudProfile();
      if (action === 'get' && data && data.paired === false && !view.pairingCode && !data.error) return pairingAction('start');
    }).catch(function (error) {
      if (request !== view.pairingRequest || view.screen !== 'pairing') return;
      view.pairingBusy = false; view.pairingDownloading = false;
      view.pairingRetryAt = Number(error.retryAt) || Date.now() + 5000;
      renderPairing(view.pairingState || {});
      if (error.code === 'ui_cancelled') status(''); else report(error);
    });
  }
  function renderPairing(data) {
    view.pairingState = data;
    if (typeof data.paired === 'boolean') view.pairingPaired = data.paired;
    else if (data.code || data.state === 'waiting') view.pairingPaired = false;
    var linked = view.pairingPaired, onboarding = view.pairingOnboarding;
    var selected = linked && onboarding && view.cloudProfile, protectedProfile = selected && selected.pinSet;
    if (data.code) view.pairingCode = data.code;
    if (data.expiresAt) { var expiry = Date.parse(data.expiresAt); view.pairingExpiresAt = isNaN(expiry) ? 0 : expiry; }
    if (data.panelLink || data.panelUrl || data.url) view.pairingUrl = data.panelLink || data.panelUrl || data.url;
    if (linked) { view.pairingCode = null; view.pairingExpiresAt = 0; view.pairingUrl = ''; }
    var pairingStatus = byId('pairing-status');
    var connectedAccount = linked && !onboarding;
    byId('pairing-view').setAttribute('data-onboarding', onboarding ? 'true' : 'false');
    pairingStatus.className = 'muted' + (view.pairingBusy ? ' pairing-loading' : connectedAccount ? ' pairing-connected' : ''); pairingStatus.setAttribute('aria-busy', view.pairingBusy ? 'true' : 'false');
    text(pairingStatus, view.pairingBusy ? view.pairingStage
      : view.pairingReady ? t("Your profile, playlists and settings are downloaded. Continue to open your library.")
      : selected ? t(protectedProfile ? "Enter the profile PIN to download playlists and settings." : "Download the selected profile to open its playlists.")
      : data.message ? uiLabel(data.message)
      : linked ? t(onboarding ? "Choose the profile you want to download." : "This device is paired")
      : t(view.pairingCode && onboarding ? "Enter this code in the TVBro panel, then check the connection." : "Pair this device"));
    byId('pairing-account-intro').hidden = byId('pairing-account-contents').hidden = linked || onboarding;
    byId('pairing-connect').hidden = linked;
    byId('pairing-intro').hidden = linked || !view.pairingCode;
    text(byId('pairing-intro'), t(onboarding ? 'Open the panel on your phone or computer, sign in, and enter this code under Devices:' : 'Scan the code or enter it under Devices in the panel.'));
    text(byId('pairing-code'), view.pairingCode || ''); text(byId('pairing-url'), view.pairingUrl || '');
    if (view.pairingCode && view.pairingUrl && view.pairingQrLink !== view.pairingUrl) {
      view.pairingQrLink = view.pairingUrl; view.pairingQrData = '';
      try { if (typeof core.pairingQrDataUri === 'function') view.pairingQrData = core.pairingQrDataUri(view.pairingUrl); } catch (_) {}
    }
    var qr = byId('pairing-qr'), qrData = view.pairingCode && view.pairingQrData;
    var pairingCard = byId('pairing-card');
    pairingCard.hidden = !view.pairingCode;
    pairingCard.className = 'pairing-card' + (qrData ? ' has-qr' : '');
    qr.hidden = !qrData;
    if (qrData) { if (qr.getAttribute('src') !== qrData) qr.src = qrData; } else qr.removeAttribute('src');
    byId('pairing-start').hidden = linked; text(byId('pairing-start'), view.pairingCode ? t("New pairing code") : t("Generate pairing code"));
    byId('pairing-check').hidden = linked || !view.pairingCode;
    byId('pairing-choose-profile').hidden = !linked || !onboarding || view.pairingReady;
    var pull = byId('pairing-pull');
    pull.hidden = !linked || view.pairingReady || onboarding && !selected;
    pull.className = 'button' + (selected ? ' button-primary' : '');
    text(byId('pairing-pull-label'), t(onboarding ? protectedProfile ? "Enter PIN and download" : "Download profile" : "Download from panel"));
    text(byId('pairing-pull-description'), onboarding ? '' : t('Choose a saved profile and download its playlists, favorites and settings to this device.'));
    byId('pairing-transfers').hidden = pull.hidden;
    byId('pairing-transfer-intro').hidden = byId('pairing-transfer-note').hidden = !connectedAccount;
    byId('pairing-continue').hidden = !onboarding || !view.pairingReady;
    byId('pairing-push').hidden = !linked || onboarding; byId('pairing-unpair').hidden = !linked || onboarding;
    var controls = byId('pairing-view').querySelectorAll('button');
    for (var i = 0; i < controls.length; i++) controls[i].disabled = view.pairingBusy && (controls[i].id !== 'pairing-back' || view.pairingDownloading);
    if (data.error) status(uiLabel(data.error), true);
    if (!view.pairingBusy) focus(view.pairingReady ? byId('pairing-continue') : linked ? pull.hidden ? byId('pairing-choose-profile') : pull : view.pairingCode ? byId('pairing-check') : byId('pairing-start'));
    schedulePairingWatch();
  }
  function leavePairing() {
    if (view.pairingDownloading) { status(t("Downloading your profile…")); return; }
    stopPairingWatch();
    var target = view.pairingReady ? 'profiles' : view.pairingReturn;
    ++view.pairingRequest; view.pairingBusy = false; view.pairingOnboarding = false; view.pairingReady = false;
    if (target === 'profile-location') showProfileLocation(byId('profile-location-cloud'));
    else if (target === 'profiles') showProfiles(); else if (target === 'setup' && view.profile && !view.sources.length) showSetup(); else showSettings('cloud');
  }
  function continuePairing() {
    if (!view.pairingReady || view.pairingBusy) return;
    var request = ++view.pairingRequest;
    view.pairingBusy = true; view.pairingStage = t('Preparing your library…'); renderPairing(view.pairingState || {}); status(view.pairingStage);
    return afterLoadingPaint().then(function () {
      if (request !== view.pairingRequest || view.screen !== 'pairing') throw cancelled();
      return refreshBootstrap();
    }).then(function () {
      if (request !== view.pairingRequest || view.screen !== 'pairing') return;
      view.pairingBusy = false;
      var config = view.sources.filter(function (row) { return row.id === view.activeSourceId; })[0] || view.sources[0];
      if (!config) throw new Error(t("This profile has no usable playlists."));
      view.source = null;
      view.pairingOnboarding = false; view.pairingReady = false; showSources(); return loadSource(config);
    }).catch(function (error) {
      if (request !== view.pairingRequest || view.screen !== 'pairing') return;
      view.pairingBusy = false; renderPairing(view.pairingState || {}); report(error);
    });
  }
  function moveCategory(key, active, list, repeat) {
    var pane = list.parentNode, live = view.screen === 'catalog';
    var home = byId('show-home'), search = byId(live ? 'channel-search' : 'media-search');
    if (live && key === 38 && active === search) { focus(home); return true; }
    if (!active || !pane.contains(active)) return false;
    var all = list.previousElementSibling.firstElementChild, towardContent = uiLanguage === 'ar' ? 37 : 39;
    if (key === 38) {
      if (active !== all) focus(active.previousElementSibling || all);
      else if (live || !repeat) focus(live ? search : home);
    } else if (key === 40) {
      focus(active === all ? list.firstElementChild : active.nextElementSibling || (live ? all : null));
    } else if (live || !repeat) {
      if (key !== towardContent) focus(home);
      else {
        var target = pane.browseFocus;
        if (!visible(target)) target = live ? firstLiveChannel() : byId('media-items').querySelector('button') || byId('media-retry');
        focus(target);
      }
    }
    return true;
  }
  function move(key, repeat) {
    var active = document.activeElement;
    if (moveSeries(key, active)) return;
    if (moveDetails(key, active)) return;
    if (moveLiveChannelList(key, active)) return;
    if (moveGuideRow(key, active)) return;
    if (moveHomeHistory(key, active)) return;
    var categoryList = !dialogs.length && !view.player && (view.screen === 'catalog' ? byId('category-list') : view.screen === 'media' && view.mediaKind !== 'favorites' && byId('media-categories'));
    if (categoryList && moveCategory(key, active, categoryList, repeat)) return;
    var root = dialogs.length ? dialogs[dialogs.length - 1].node : view.player ? byId('player-chrome') : view.setupLoad ? byId('setup-progress') : view.screen === 'settings' ? byId('settings-view') : byId('app-shell');
    var nodes = root.querySelectorAll('[data-nav]');
    if (!dialogs.length && view.screen === 'settings') {
      var rows = Array.prototype.filter.call(nodes, visible), index = rows.indexOf(active);
      if (key === 38 || key === 40) focus(rows[index < 0 ? 0 : index + (key === 38 ? -1 : 1)]);
      else {
        var towardBack = key === (uiLanguage === 'ar' ? 39 : 37);
        if (towardBack) {
          if (index > 0) view.settingsLastRow = active.getAttribute('data-setting-key');
          focus(rows[0]);
        } else if (index <= 0) focusSetting(view.settingsLastRow);
      }
      return;
    }
    // The TV action row can wrap with translated labels. Left/right must still
    // reach every action in reading order, including the next visual row.
    if (!dialogs.length && view.player && (key === 37 || key === 39)) {
      var controls = root.querySelector('.player-controls');
      if (controls && controls.contains(active)) {
        var actions = Array.prototype.filter.call(controls.querySelectorAll('[data-nav]'), visible);
        var actionIndex = actions.indexOf(active), nextIndex = actionIndex + (key === 37 ? -1 : 1);
        if (actionIndex >= 0) { if (nextIndex >= 0 && nextIndex < actions.length) focus(actions[nextIndex]); return; }
      }
    }
    if (!active || !visible(active) || !root.contains(active)) { for (var first = 0; first < nodes.length; first++) if (visible(nodes[first])) { focus(nodes[first]); break; } return; }
    var origin = active.getBoundingClientRect(), best = null, score = Infinity;
    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i]; if (node === active || !visible(node)) continue;
      var rect = node.getBoundingClientRect(), dx = (rect.left + rect.right - origin.left - origin.right) / 2, dy = (rect.top + rect.bottom - origin.top - origin.bottom) / 2;
      var primary = key === 37 ? -dx : key === 39 ? dx : key === 38 ? -dy : dy;
      var secondary = key === 37 || key === 39 ? Math.abs(dy) : Math.abs(dx), next = primary + secondary * 3;
      if (primary > 2 && next < score) { best = node; score = next; }
    }
    if (categoryList && best && best.hasAttribute('data-category-id') && key === (uiLanguage === 'ar' ? 39 : 37)) {
      var pane = categoryList.parentNode;
      if (active.classList.contains('media-card') || active.classList.contains('guide-channel') || active.classList.contains('channel-row')) pane.browseFocus = active;
      best = pane.lastCategory || pane.querySelector('[aria-pressed="true"]');
    }
    focus(best);
  }
  function moveLiveChannelList(key, active) {
    if (dialogs.length || view.player || view.screen !== 'catalog' || usesLiveGuide() || key !== 38 && key !== 40) return false;
    var list = byId('channel-list'), value = active && active.getAttribute && active.getAttribute('data-live-index');
    if (!active || !list.contains(active) || value === null) return false;
    var index = Number(value);
    if (!isFinite(index) || Math.floor(index) !== index) return false;
    var next = index + (key === 38 ? -1 : 1);
    view.liveFocusIndex = index;
    if (next < 0 || next >= view.filtered.length) return false;
    view.liveFocusIndex = next;
    var nextPage = Math.floor(next / livePageSize);
    if (nextPage !== view.page) {
      view.page = nextPage; renderChannels();
      focus(byId('channel-row-' + next));
      loadNowNext(view.filtered.slice(view.page * livePageSize, (view.page + 1) * livePageSize));
    } else focus(byId('channel-row-' + next));
    return true;
  }
  function moveGuideRow(key, active) {
    if (dialogs.length || view.player || view.screen !== 'catalog' || !usesLiveGuide() || key !== 38 && key !== 40) return false;
    var grid = byId('guide-grid');
    if (!active || !grid.contains(active) || active.getAttribute('data-guide-index') === null) return false;
    var index = Number(active.getAttribute('data-guide-index')) + (key === 38 ? -1 : 1);
    if (index < 0) return false;
    if (index >= view.filtered.length) return true;
    view.liveFocusIndex = index;
    var channel = view.filtered[index], record = guideRenderState && guideRenderState.records[String(channel.id)];
    if (!record || record.index !== index) {
      view.guideStartIndex = Math.max(0, Math.min(Math.max(0, view.filtered.length - guideWindowSize), index - 6));
      var channels = view.filtered.slice(view.guideStartIndex, view.guideStartIndex + guideWindowSize);
      renderGuide(channels, view.guideFrom, view.guideFrom + 2 * 3600000);
      record = guideRenderState.records[String(channel.id)];
    }
    var target = record.row.firstChild;
    if ((' ' + active.className + ' ').indexOf(' guide-channel ') < 0) {
      var origin = active.getBoundingClientRect(), center = (origin.left + origin.right) / 2, distance = Infinity;
      var programmes = record.timeline.querySelectorAll('.guide-programme');
      for (var i = 0; i < programmes.length; i++) {
        var rect = programmes[i].getBoundingClientRect(), delta = Math.abs((rect.left + rect.right) / 2 - center);
        if (delta < distance) { target = programmes[i]; distance = delta; }
      }
    }
    focus(target); return true;
  }
  function beginEditing(input) {
    if (input.readOnly) { input.blur(); input.readOnly = false; input.classList.add('is-editing'); }
    focus(input);
  }
  function endEditing(input) { input.readOnly = true; input.classList.remove('is-editing'); input.blur(); focus(input); }
  function clearMediaSearch() { window.clearTimeout(mediaSearchTimer); mediaSearchTimer = null; byId('media-search').value = ''; view.mediaPage = 1; view.mediaSlice = 0; if (view.mediaKind === 'favorites') renderFavoriteItems(); else fetchMedia(); focus(byId('media-search')); }
  function back() {
    stopSeekHold();
    if (dialogs.length && dialogs[dialogs.length - 1].followsPlayback && playerZapDigits) { cancelPlayerZap(); return; }
    if (dialogs.length && dialogs[dialogs.length - 1].lockClose) return;
    if (dialogs.length) { closeDialog(true); return; }
    if (view.screen === 'language') { leaveLanguage(); return; }
    if (view.screen === 'pairing') { leavePairing(); return; }
    if (view.setupLoad && view.setupLoad.reloading) return;
    if (view.profileSelecting) {
      ++view.request; profileSelectionBusy(false); status('');
      var cancelledRequest = view.request;
      query('sources.cancel').catch(function (error) { if (cancelledRequest === view.request && view.screen === 'profiles') report(error); }); return;
    }
    if (view.busy) {
      ++view.request; ++view.playbackRequest; busy(false);
      var request = view.request; showSources();
      query('sources.cancel').then(function () { return query('sources.list'); }).then(function (sources) {
        if (request === view.request && view.screen === 'sources') { view.sources = array(sources); renderSources(); }
      }).catch(function (error) { if (request === view.request) report(error); }); return;
    }
    if (view.setupLoad && view.setupLoad.error) {
      view.setupLoad = null; status(''); focus(byId(view.screen + '-view').querySelector('[data-nav]')); return;
    }
    if (view.player) { if (playerZapPending || playerZapDigits) cancelPlayerZap(); else if (!view.playerReady) returnFromPlayer(); else if (view.chrome) showChrome(false); else returnFromPlayer(); return; }
    if (view.screen === 'catalog' && byId('channel-search').value) { window.clearTimeout(searchTimer); searchTimer = null; byId('channel-search').value = ''; view.page = 0; renderChannels(); focus(byId('channel-search')); return; }
    if (view.screen === 'media' && byId('media-search').value) { clearMediaSearch(); return; }
    if (view.screen === 'recordings') { var trigger = view.recordingReturnFocus; showHome('home-recordings'); focus(visible(trigger) ? trigger : byId('home-recordings')); return; }
    if (view.screen === 'catalog' || view.screen === 'media') { showHome(view.screen === 'media' ? 'home-' + view.mediaKind : 'home-live'); return; }
    if (view.screen === 'settings') { leaveSettings(); return; }
    if (view.screen === 'sources' && view.editSource) { cancelSourceEdit(); focus(byId('kind-' + view.kind)); return; }
    if (view.screen === 'sources' && view.sourceSetup) { showSetup(); return; }
    if (view.screen === 'setup') { showProfiles(); return; }
    if (view.screen === 'profiles' && view.manageProfiles) { view.manageProfiles = false; renderProfiles(); focus(byId('manage-profiles')); return; }
    if (view.screen === 'profiles' && view.settingsProfiles) { view.settingsProfiles = false; showSettings('profiles'); return; }
    requestExit();
  }
  function onKey(event) {
    var rawKey = event.keyCode || event.which, key = rawKey, active = document.activeElement;
    var editable = active && active.hasAttribute && active.hasAttribute('data-editable');
    if (typeof window !== 'undefined' && window.TVBroPlatformAdapters && typeof window.TVBroPlatformAdapters.normalizeKey === 'function') key = window.TVBroPlatformAdapters.normalizeKey(key);
    // Philips shares code 8 with Backspace. An empty field can leave edit mode.
    if (rawKey === 8 && editable && !active.readOnly && (key === 8 || active.value)) return;
    if (seekHold && seekHold.key !== key) stopSeekHold();
    var isBack = key === 10009 || key === 27 || key === 8 || key === 65385 && editable && !active.readOnly;
    var topDialog = dialogs[dialogs.length - 1];
    if (event.repeat && (isBack || (key === 13 || key === 65376) &&
        (view.screen === 'settings' || topDialog && topDialog.trialBrowser === active))) {
      event.preventDefault(); return;
    }
    if (editable && !active.readOnly && !(view.screen === 'settings' && key === 9)) {
      if (key === 13 || key === 65376 || isBack && key !== 8) { event.preventDefault(); endEditing(active); }
      // A TV browser can apply spatial navigation even inside an editable URL.
      if ((key === 37 || key === 39) && active.hasAttribute('data-provider-url') &&
          !event.isComposing && !event.shiftKey && !event.ctrlKey && !event.altKey && !event.metaKey) {
        var start = active.selectionStart, end = active.selectionEnd;
        var offset = start === end ? 1 : 0;
        var caret = Math.max(0, Math.min(active.value.length, key === 37 ? start - offset : end + offset));
        event.preventDefault(); active.setSelectionRange(caret, caret);
      }
      return;
    }
    if (isBack) {
      event.preventDefault();
      if (!dialogs.length && view.player && scrub) { cancelScrub(); return; }
      back(); return;
    }
    if (key === 9 && view.screen === 'settings') {
      if (editable && !active.readOnly) endEditing(active);
      var root = dialogs.length ? dialogs[dialogs.length - 1].node : byId('settings-view');
      var rows = Array.prototype.filter.call(root.querySelectorAll('[data-nav]'), visible), index = rows.indexOf(active);
      event.preventDefault();
      if (rows.length) focus(rows[index < 0 ? 0 : (index + (event.shiftKey ? -1 : 1) + rows.length) % rows.length]);
      return;
    }
    if (!dialogs.length && view.player && view.chrome && active === byId('player-progress-track') && !active.disabled) {
      if (key === 37 || key === 39) { event.preventDefault(); adjustScrub(key === 37 ? -10 : 10); return; }
      if (key === 13 || key === 65376) { event.preventDefault(); if (!event.repeat) commitScrub(); return; }
    }
    var channelPanel = topDialog;
    if (channelPanel && !channelPanel.followsPlayback) channelPanel = null;
    if (!dialogs.length && view.player && key === 457) { event.preventDefault(); if (!event.repeat) { showChrome(true); focus(byId('play-pause')); } return; }
    if (view.player && playerChannels().length && (key === 458 || key === 10073) && (!dialogs.length || dialogs[dialogs.length - 1].playerChannels)) {
      event.preventDefault(); if (!event.repeat) { if (dialogs.length) closeDialog(true); else openPlayerChannels(); } return;
    }
    if ((!dialogs.length || channelPanel) && view.player && playerChannels().length && key === 10190) { event.preventDefault(); if (!event.repeat) previousPlayerChannel(); return; }
    if ((!dialogs.length || channelPanel) && view.player && playerChannels().length && (key >= 48 && key <= 57 || key >= 96 && key <= 105)) {
      event.preventDefault(); if (!event.repeat) zapDigit(key >= 96 ? key - 96 : key - 48); return;
    }
    if ((!dialogs.length || channelPanel) && view.player && view.channel && view.playingState.isLive && (key === 427 || key === 428 || key === 33 || key === 34)) {
      event.preventDefault(); zap(key === 427 || key === 33 ? 1 : -1); return;
    }
    if (!dialogs.length && view.player && (key === 10252 || key === 415 || key === 19)) {
      event.preventDefault(); var playing = platform.getState().playing;
      if (key === 10252 || key === 415 && !playing || key === 19 && playing) control(playPause); return;
    }
    if (!dialogs.length && view.player && key === 413) { event.preventDefault(); stopPlayback(true); return; }
    if (!dialogs.length && view.player && (key === 412 || key === 417)) { event.preventDefault(); if (!event.repeat) startSeekHold(key, key === 412 ? -10 : 10); return; }
    if (key === 13 || key === 65376) {
      if (channelPanel) {
        event.preventDefault();
        if (!event.repeat) {
          if (playerZapPending || playerZapDigits) commitZap();
          else channelPanel.activateSelected();
        }
        return;
      }
      if (!dialogs.length && view.player && (playerZapPending || playerZapDigits)) { event.preventDefault(); if (!event.repeat) commitZap(); return; }
      event.preventDefault(); if (!dialogs.length && view.player && !view.chrome) { showChrome(true); focus(byId('play-pause')); return; }
      if (!dialogs.length && view.player && view.chrome && visible(active) && (active === byId('seek-back') || active === byId('seek-forward'))) {
        if (!event.repeat) startSeekHold(key, active === byId('seek-back') ? -10 : 10); return;
      }
      if (editable) { beginEditing(active); return; }
      if (visible(active) && active.click) active.click(); return;
    }
    if (key >= 37 && key <= 40) {
      event.preventDefault();
      var step = key === 38 ? -1 : key === 40 ? 1 : 0;
      if (channelPanel) {
        if (step) { cancelPlayerZap(); channelPanel.moveSelection(step); }
      } else if (!dialogs.length && view.player && !view.chrome) {
        if (playerChannels().length) {
          if (step) { if (!event.repeat) openPlayerChannels(true, step); }
          else if (!event.repeat && key === 37) openPlayerChannels(true, 0);
          else if (!event.repeat && key === 39) {
            if (previousPlayer && previousPlayer.sourceId === view.sourceId && previousPlayer.profileId === (view.profile && view.profile.id) && channelIndex(playerChannels(), previousPlayer.channel) >= 0) previousPlayerChannel();
            else { showChrome(true); focus(byId('play-pause')); }
          }
        } else if (key === 37 || key === 39) { if (!event.repeat) startSeekHold(key, key === 37 ? -10 : 10); }
        else { showChrome(true); focus(byId('play-pause')); }
      }
      else {
        if (view.screen === 'language' && !dialogs.length && key === 38 && active === byId('language-continue')) {
          var choices = byId('language-list'); focus(choices.querySelector('[aria-pressed="true"]') || choices.firstChild);
        } else { if (view.player && !dialogs.length) showChrome(true); move(key, event.repeat); }
      }
    }
    if (key === 9 && dialogs.length) {
      var nodes = dialogs[dialogs.length - 1].node.querySelectorAll('[data-nav]'), candidates = [];
      for (var i = 0; i < nodes.length; i++) if (visible(nodes[i])) candidates.push(nodes[i]);
      event.preventDefault(); if (candidates.length) focus(candidates[(candidates.indexOf(active) + (event.shiftKey ? -1 : 1) + candidates.length) % candidates.length]);
    }
  }
  function bind(id, action) { byId(id).addEventListener('click', action); }
  captureStaticUi(document.body); applyUiLanguage('en');
  byId('brand-logo').addEventListener('error', function () { this.hidden = true; }); byId('pairing-qr').addEventListener('error', function () { this.hidden = true; });
  document.addEventListener('keydown', onKey);
  document.addEventListener('keyup', onKeyUp);
  window.addEventListener('blur', stopSeekHold);
  ['keydown', 'keyup', 'focusin', 'input', 'pointerdown', 'pointerup', 'pointermove', 'mousedown', 'mouseup', 'mousemove', 'touchstart', 'touchend', 'wheel'].forEach(function (name) {
    document.addEventListener(name, resetPreviewIdleTimer, true);
  });
  document.addEventListener('scroll', scheduleArtwork, true); document.addEventListener('focusin', scheduleArtwork);
  document.addEventListener('visibilitychange', function () {
    stopPairingWatch();
    var record = dialogs[dialogs.length - 1];
    if (record && record.resetPremiumCarousel) record.resetPremiumCarousel();
    if (document.hidden) { stopSeekHold(); cancelPlayerZap(); window.clearTimeout(channelNowNextTimer); channelNowNextTimer = null; }
    resetPreviewIdleTimer();
    if (!document.hidden) scheduleArtwork();
    if (!document.hidden && view.screen === 'pairing' && !view.pairingBusy && !dialogs.length) pairingAction('get');
    if (!document.hidden) { refreshProfileListing(); refreshHomeTrial(false); }
  });
  window.addEventListener('online', function () { refreshProfileListing(); refreshHomeTrial(false); });
  window.addEventListener('pagehide', function () { stopPairingWatch(); cancelPreviewIdleTimer(); cancelPlayerZap(); window.clearTimeout(channelNowNextTimer); channelNowNextTimer = null; });
  document.addEventListener('blur', function (event) { if (event.target.hasAttribute && event.target.hasAttribute('data-editable')) { event.target.readOnly = true; event.target.classList.remove('is-editing'); } }, true);
  bind('show-home', function () { showHome(view.screen === 'media' ? 'home-' + view.mediaKind : 'home-live'); }); bind('show-sources', showSources); bind('show-settings', openSettings); bind('settings-back', leaveSettings);
  bind('home-trial', function () { refreshHomeTrial(true); });
  bind('language-continue', function () { saveLanguage(uiLanguage); }); bind('language-back', leaveLanguage);
  bind('profile-location-local', function () { profileForm(null); });
  bind('profile-location-cloud', function () { showPairing(true, 'profile-location'); });
  bind('show-profiles', openProfiles);
  bind('add-profile', function () { profileForm(null); }); bind('manage-profiles', function () { view.manageProfiles = !view.manageProfiles; renderProfiles(); focus(byId('profile-list').querySelector('button')); });
  bind('download-cloud', function () { showPairing(true, 'profiles'); });
  bind('setup-source', function () { showSources(true); }); bind('setup-cloud', function () { showPairing(true, 'setup'); });
  bind('setup-load-edit', function () {
    if (!view.setupLoad || view.busy) return;
    var config = view.setupLoad.config;
    showSources(true); editSource(config, true);
  });
  bind('setup-load-refresh', reloadSetupProfile);
  bind('setup-load-retry', function () { if (view.setupLoad && !view.busy) loadSource(view.setupLoad.config); });
  bind('setup-demo', useDemo); bind('setup-back', showProfiles);
  bind('skip-profile', function () { if (view.profile) selectExistingProfile(view.profile); });
  ['m3u', 'xtream', 'stalker'].forEach(function (kind) { bind('kind-' + kind, function () { view.kind = kind; renderFields(); focus(byId('source-label')); }); });
  bind('cancel-source-edit', function () { cancelSourceEdit(); focus(byId('kind-' + view.kind)); });
  ['live', 'movie', 'series', 'favorites'].forEach(function (kind) { bind('home-' + kind, function () { if (kind === 'live') showLive(); else showMedia(kind); }); });
  bind('home-recordings', showRecordings); bind('record-current-channel', recordCurrentChannel);
  bind('recordings-refresh', loadRecordings); bind('recordings-retry', loadRecordings);
  bind('previous-page', function () { page(-1); }); bind('next-page', function () { page(1); });
  bind('home-history-previous', function () { pageHistory(-1); }); bind('home-history-next', function () { pageHistory(1); });
  byId('channel-search').addEventListener('input', function () { window.clearTimeout(searchTimer); var request = view.request; searchTimer = window.setTimeout(function () { searchTimer = null; if (request !== view.request || view.screen !== 'catalog') return; view.page = 0; renderChannels(); }, 180); });
  bind('clear-channel-search', function () { window.clearTimeout(searchTimer); searchTimer = null; byId('channel-search').value = ''; view.page = 0; focus(byId('channel-search')); renderChannels(); });
  byId('media-search').addEventListener('input', function () { window.clearTimeout(mediaSearchTimer); var request = view.request, kind = view.mediaKind; mediaSearchTimer = window.setTimeout(function () { mediaSearchTimer = null; if (request !== view.request || kind !== view.mediaKind || view.screen !== 'media') return; view.mediaPage = 1; view.mediaSlice = 0; if (view.mediaKind === 'favorites') renderFavoriteItems(); else fetchMedia(); }, 250); });
  bind('clear-media-search', clearMediaSearch); bind('media-previous', function () { mediaPage(-1); }); bind('media-next', function () { mediaPage(1); });
  byId('media-view').querySelector('.media-panel').addEventListener('scroll', scheduleSeriesScroll);
  byId('media-items').addEventListener('focusin', scheduleSeriesScroll); bind('media-retry', loadSeriesMore);
  bind('return-catalog', returnFromPlayer); bind('stop-player', function () { stopPlayback(true); }); bind('play-pause', function () { control(playPause); });
  bind('seek-back', function () { seek(-10); }); bind('seek-forward', function () { seek(10); });
  bind('player-progress-track', seekBarClick); bind('player-go-live', goLive);
  bind('hide-player-controls', function () { stopSeekHold(); showChrome(false); });
  bind('previous-episode', function () { changeEpisode(-1); }); bind('next-episode', function () { changeEpisode(1); });
  bind('player-favorite', function () { toggleFavorite({ channel: view.channel || undefined, item: view.item || undefined, sourceId: view.sourceId }); });
  bind('player-record', recordCurrentChannel);
  bind('player-settings', playerSettings); bind('player-episodes', function () { if (view.episodes) showChildren(view.episodes.parent, view.episodes.sourceId); });
  bind('player-channels', openPlayerChannels); bind('player-previous', previousPlayerChannel);
  bind('player-audio', function () { trackOptions('audio'); }); bind('player-subtitles', function () { trackOptions('subtitle'); });
  bind('show-guide', showGuide); bind('guide-retry', retryGuide); bind('guide-search', searchProgrammes); bind('guide-earlier', function () { view.guideFrom -= 3600000; fetchGuide(); }); bind('guide-later', function () { view.guideFrom += 3600000; fetchGuide(); });
  bind('live-lock-category', function () { parentalToggle('category', view.category, 'live'); }); bind('live-lock-channel', function () { if (view.channel) parentalToggle('channel', view.channel.id, 'live'); }); bind('media-lock-category', function () { parentalToggle('category', view.mediaCategory, view.mediaKind); });
  bind('guide-now', function () { view.guideFrom = Date.now() - Date.now() % 1800000; fetchGuide(); });
  byId('guide-grid').addEventListener('scroll', onGuideScroll);
  byId('channel-list').addEventListener('scroll', onChannelListScroll);
  bind('pairing-choose-profile', function () { chooseCloudProfile(); });
  bind('pairing-continue', continuePairing); bind('pairing-back', leavePairing); ['start', 'check', 'pull', 'push', 'unpair'].forEach(function (action) {
    bind('pairing-' + action, function () { if (action === 'unpair') confirmAction(t("Unpair this device?"), t("Downloaded sources and favorites will stay on this TV."), function () { return query('pairing.unpair').then(function (data) { view.pairingCode = null; view.cloudProfile = null; text(byId('pairing-profile'), ''); renderPairing(data || {}); return refreshBootstrap(); }); }); else pairingAction(action); });
  });
  byId('source-form').addEventListener('submit', function (event) {
    event.preventDefault(); if (view.busy) return;
    var request = ++view.request, profileId = view.profile && view.profile.id;
    var config = { kind: view.kind, label: byId('source-label').value, fields: {}, settings: {} };
    if (view.editSource) config.id = view.editSource.id;
    Object.keys(fieldInputs).forEach(function (key) { config.fields[key] = fieldInputs[key].value; });
    busy(true); status(t("Saving source…"));
    query(view.editSource ? 'sources.update' : 'sources.add', { config: config }).then(function (sources) {
      if (request !== view.request) { if (view.profile && view.profile.id === profileId && view.screen === 'sources') { view.sources = array(sources); renderSources(); } return; }
      view.sources = array(sources); view.sourceSetup = false; cancelSourceEdit(); renderSources(); busy(false);
      var saved = config.id ? view.sources.filter(function (row) { return row.id === config.id; })[0] : view.sources[view.sources.length - 1]; if (saved) return loadSource(saved);
    }).catch(function (error) { if (request === view.request) { busy(false); report(error, t("Could not save the source.")); } });
  });
  window.addEventListener('resize', function () {
    scheduleArtwork(); if (seriesList) seriesList.layout = null; scheduleSeriesScroll();
    if (view.screen === 'settings') {
      var root = dialogs.length ? dialogs[dialogs.length - 1].node : byId('settings-view');
      if (root.contains(document.activeElement)) focus(document.activeElement);
    }
    var rect = view.player && view.playerReady ? fullRect() : view.preview ? previewRect() : null;
    if (rect) { nativeRect(rect); query('player.rect', { rect: rect }).catch(report); }
  });
  if (!platform || typeof platform.query !== 'function' || !validation || !validation.KIND_FIELDS) { busy(true); status(t("Could not start the app."), true); return; }
  busy(true); status(t("Starting TVBro…")); platform.onState(updatePlayer); updatePlayer(platform.getState());
  refreshBootstrap().then(function () {
    busy(false); view.deviceLanguage = deviceLanguage(view.languages);
    if (!view.languageSelected) {
      applyUiLanguage(view.deviceLanguage || 'en'); showLanguage(false);
    } else routeAfterLanguage();
  }).catch(function (error) { busy(false); status(bootFailureMessage(error), true); });
}());
