# Reguly R8/ProGuard dla Fitter Welder Pro.
# Wtyczka Flutter Gradle sama dodaje keepy dla silnika i zarejestrowanych
# pluginow, ale ponizej trzymamy jawnie rzeczy, ktore R8 lubi wyciac przez
# refleksje albo o ktore sypie ostrzezeniami przy budowie.

# ── Flutter engine ─────────────────────────────────────────────────────────
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.embedding.** { *; }
-dontwarn io.flutter.**

# ── Google Play Core / feature delivery ────────────────────────────────────
# Flutter odwoluje sie do Play Core (deferred components / SplitCompat). Nawet
# gdy apka ich nie uzywa, R8 sypie "missing class" i wywala build — wyciszamy.
-dontwarn com.google.android.play.core.**
-keep class com.google.android.play.core.** { *; }

# ── Zachowaj adnotacje i sygnatury (potrzebne wtyczkom natywnym) ────────────
-keepattributes *Annotation*
-keepattributes Signature
-keepattributes InnerClasses
-keepattributes EnclosingMethod

# ── Wtyczki natywne uzywane w apce ─────────────────────────────────────────
# image_picker / file_picker / share_plus / path_provider / sqflite /
# url_launcher / shared_preferences — komunikuja sie przez MethodChannel i sa
# objete keepami Fluttera, ale nie ruszamy ich klas API na wszelki wypadek.
-keep class androidx.lifecycle.** { *; }
-keep class com.mr.flutter.plugin.filepicker.** { *; }

# ── flutter_local_notifications (przypomnienia o uprawnieniach spawacza) ────
# README wtyczki: od v19 reguly Gson dostarcza sam Gson (consumer rules w jar),
# wiec osobne reguly Gson nie sa potrzebne. Trzymamy jednak modele wtyczki bez
# obfuskacji: zaplanowane powiadomienia leza w SharedPreferences jako JSON
# (Gson, refleksja po nazwach pol) i sa odczytywane po restarcie telefonu
# i po AKTUALIZACJI aplikacji (ScheduledNotificationBootReceiver). Inna
# obfuskacja nazw pol w nowym buildzie = przypomnienia zaplanowane przez
# stary build nie odczytaja sie po update. Ikona powiadomien: res/raw/keep.xml.
-keep class com.dexterous.flutterlocalnotifications.** { *; }
-dontwarn com.dexterous.flutterlocalnotifications.**
# flutter_tts (alarm timera) — MethodChannel + callbacki
# RecognitionListener / UtteranceProgressListener wolane przez system. Keepy
# Fluttera je obejmuja; jawnie, zeby R8 nie wycial klas pluginow.
-keep class com.eyedeadevelopment.fluttertts.** { *; }

# Timer spawalniczy: vibration (dluga wibracja na koniec odliczania),
# wakelock_plus (ekran nie gasnie w trakcie; klasy Pigeon), device_info_plus
# (zaleznosc vibration). MethodChannel/Pigeon — jawnie, jak pozostale wtyczki.
-keep class com.benjaminabel.vibration.** { *; }
-keep class dev.fluttercommunity.plus.wakelock.** { *; }
-keep class dev.fluttercommunity.plus.device_info.** { *; }
# image_picker (zdjecie numeru wytopu z aparatu) — FileProvider wskazywany
# z manifestu wtyczki po nazwie klasy.
-keep class io.flutter.plugins.imagepicker.** { *; }

# ML Kit and Firebase instantiate manifest registrars by reflection.
# Keeping class names alone loses the public constructors in R8 full mode.
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
}

# Kotlin metadata (bez tego niektore biblioteki gubia informacje o typach).
-keep class kotlin.Metadata { *; }
-dontwarn kotlin.**
