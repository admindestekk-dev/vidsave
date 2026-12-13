# Notification models are serialized by Gson, including for scheduled alarms.
-keep class com.dexterous.flutterlocalnotifications.models.** { *; }

# Flutter, Gson, FFmpeg Kit and the other Android dependencies supply their own
# consumer rules. Dynamically named notification resources are kept in res/raw/keep.xml.
