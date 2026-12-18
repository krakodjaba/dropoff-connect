# gomobile-generated libXray entrypoints are invoked reflectively.
-keep class libXray.** { *; }
-keep class libxray.** { *; }
-keep class go.** { *; }
-keepclasseswithmembers class * { native <methods>; }
