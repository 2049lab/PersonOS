# Shared by the two offline localization probes. Do not register production URL schemes.
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/"
export PERSONOS_HOME="$run/data" PERSONOS_MEDIA="$run/media"
contents="$run/PersonOSLanguageCheck.app/Contents"
binary="$contents/MacOS/PersonOSLanguageCheck"
mkdir -p "$HOME" "$TMPDIR" "$contents/MacOS" "$contents/Resources"
cp Mac/Info.plist "$contents/Info.plist"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    plutil -replace "$key" -string PersonOSLanguageCheck "$contents/Info.plist"
done
plutil -replace CFBundleIdentifier -string org.example.PersonOSLanguageCheck "$contents/Info.plist"
plutil -remove CFBundleURLTypes "$contents/Info.plist"
plutil -remove CFBundleIconFile "$contents/Info.plist"
plutil -insert LSBackgroundOnly -bool YES "$contents/Info.plist"

check_failure_exit() {
    local result=0
    "$binary" --negative 2>"$run/negative.log" || result=$?
    if [[ "$result" != 1 ]] || ! grep -Fq 'Unexpected label for en: 未翻译的测试标签' "$run/negative.log"; then
        cat "$run/negative.log" >&2
        echo "Expected a diagnostic and exit 1, received $result" >&2
        exit 1
    fi
    echo 'OK controlled failure returned 1 before UI setup'
}
