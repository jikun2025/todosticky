@echo off
rem ============================================================
rem  TodoSticky Android APK - manual build pipeline (no Gradle)
rem  Requires:
rem    - Android SDK: build-tools 35.0.0 + platforms;android-35
rem      (C:\Android\android-sdk, adjust SDK/BT vars if moved)
rem    - JDK 8  (javac -source/-target 8)
rem    - JDK 17 (runs d8.jar / apksigner.jar: class v55)
rem  Usage: double-click or run build.cmd in this folder.
rem ============================================================
setlocal
set SDK=C:\Android\android-sdk
set BT=%SDK%\build-tools\35.0.0
set AJ=%SDK%\platforms\android-35\android.jar
set J8="C:\Program Files\Java\jdk1.8.0_211\bin\javac.exe"
set J17="C:\Program Files\Eclipse Adoptium\jdk-17.0.17.10-hotspot\bin\java"

rmdir /s /q build 2>nul
mkdir build\obj build\dex

echo [1/7] aapt2 compile
"%BT%\aapt2.exe" compile --dir res -o build\res.zip || exit /b 1

echo [2/7] aapt2 link
"%BT%\aapt2.exe" link -o build\app.unsigned.apk --manifest AndroidManifest.xml -I "%AJ%" build\res.zip || exit /b 1

echo [3/7] javac (JDK8 target)
%J8% -encoding UTF-8 -source 8 -target 8 -bootclasspath "%AJ%" -d build\obj src\com\todosticky\MainActivity.java || exit /b 1

echo [4/7] d8 (JDK17)
cd build\obj
%J17% -cp "%BT%\lib\d8.jar" com.android.tools.r8.D8 --release --min-api 21 --lib "%AJ%" --output ..\dex com\todosticky\MainActivity.class "com\todosticky\MainActivity$1.class" "com\todosticky\MainActivity$2.class" "com\todosticky\MainActivity$NativeHttp$1.class" "com\todosticky\MainActivity$NativeHttp.class" "com\todosticky\MainActivity$NativeIO.class" || exit /b 1
cd ..\..

echo [5/7] pack dex + assets
rem add dex from inside its folder so the zip entry is clean "classes.dex"
pushd build\dex
"%BT%\aapt.exe" add ..\app.unsigned.apk classes.dex >nul || exit /b 1
popd
"%BT%\aapt.exe" add build\app.unsigned.apk assets/index.html assets/app.js >nul || exit /b 1

echo [6/7] zipalign
"%BT%\zipalign.exe" -f -p 4 build\app.unsigned.apk build\app.aligned.apk || exit /b 1

echo [7/7] sign + verify
if not exist keystore\todosticky.keystore (
  %J17% -version >nul
  keytool -genkeypair -keystore keystore\todosticky.keystore -alias todosticky -keyalg RSA -keysize 2048 -validity 10000 ^
    -storepass todosticky123 -keypass todosticky123 ^
    -dname "CN=TodoSticky, OU=Personal, O=TodoSticky, L=N/A, ST=N/A, C=CN" || exit /b 1
)
%J17% -cp "%BT%\lib\apksigner.jar" com.android.apksigner.ApkSignerTool sign --ks keystore\todosticky.keystore --ks-key-alias todosticky --ks-pass pass:todosticky123 --key-pass pass:todosticky123 --v1-signing-enabled true --v2-signing-enabled true --out build\TodoSticky-v1.0.0.apk build\app.aligned.apk || exit /b 1
%J17% -cp "%BT%\lib\apksigner.jar" com.android.apksigner.ApkSignerTool verify build\TodoSticky-v1.0.0.apk && echo BUILD OK: build\TodoSticky-v1.0.0.apk
