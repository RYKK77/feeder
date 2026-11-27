#!/bin/zsh
# Build feeder.apk without Gradle: aapt2 -> javac -> d8 -> zipalign -> apksigner.
set -euo pipefail
cd "$(dirname "$0")"

export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}
export PATH="$JAVA_HOME/bin:$PATH"
SDK=${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}
BT=$SDK/build-tools/35.0.0
JAR=$SDK/platforms/android-36/android.jar

# Signing key lives outside the project so updates keep the same signature.
KEYDIR=~/.config/tuya-feeder
KS=$KEYDIR/feeder-apk.keystore
PASSFILE=$KEYDIR/feeder-apk.pass

rm -rf build && mkdir -p build/gen build/classes build/dex

"$BT/aapt2" compile --dir res -o build/res.zip
"$BT/aapt2" link -o build/base.apk -I "$JAR" --manifest AndroidManifest.xml \
  -A assets --java build/gen build/res.zip

javac --release 11 -classpath "$JAR" -d build/classes \
  $(find src build/gen -name '*.java')

"$BT/d8" --release --min-api 29 --lib "$JAR" --output build/dex \
  $(find build/classes -name '*.class')

cp build/base.apk build/unsigned.apk
(cd build/dex && zip -q -j ../unsigned.apk classes.dex)
"$BT/zipalign" -f -p 4 build/unsigned.apk build/aligned.apk

if [[ ! -f $KS ]]; then
  mkdir -p $KEYDIR
  (umask 077; openssl rand -hex 16 > $PASSFILE)
  keytool -genkeypair -keystore $KS -storepass "$(cat $PASSFILE)" -keypass "$(cat $PASSFILE)" \
    -alias feeder -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Feeder" >/dev/null 2>&1
  chmod 600 $KS
fi
"$BT/apksigner" sign --ks $KS --ks-key-alias feeder --ks-pass file:$PASSFILE \
  --out feeder.apk build/aligned.apk
"$BT/apksigner" verify feeder.apk
ls -l feeder.apk
