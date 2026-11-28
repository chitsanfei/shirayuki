#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_DIR="$REPO_ROOT/docs/screenshots"

SCREENSHOT_THEME="${SHIRAYUKI_SCREENSHOT_THEME:-light}"
SCREENSHOT_LANGUAGE="${SHIRAYUKI_SCREENSHOT_LANGUAGE:-zh-Hans}"
SIMULATOR_NAME="${SIMULATOR_NAME:-}"

EXPECTED_FILES=(
  "iphone-recommended.png"
  "iphone-latest.png"
  "iphone-categories.png"
  "iphone-profile.png"
  "iphone-settings.png"
  "iphone-reader.png"
)

select_developer_dir() {
  if [[ -n "${DEVELOPER_DIR:-}" && -d "$DEVELOPER_DIR" ]]; then
    export DEVELOPER_DIR
    return 0
  fi

  if xcodebuild -version >/dev/null 2>&1 && xcrun simctl help >/dev/null 2>&1; then
    return 0
  fi

  local candidates=(
    "/Applications/Xcode_26.5.app/Contents/Developer"
    "/Applications/Xcode_26.4.1.app/Contents/Developer"
    "/Applications/Xcode_26.4.app/Contents/Developer"
    "/Applications/Xcode_26.2.app/Contents/Developer"
    "/Applications/Xcode.app/Contents/Developer"
  )

  for candidate in "${candidates[@]}"; do
    if [[ -d "$candidate" ]]; then
      export DEVELOPER_DIR="$candidate"
      return 0
    fi
  done

  echo "Error: Xcode developer directory not found. Set DEVELOPER_DIR or run xcode-select." >&2
  exit 1
}

pick_or_create_simulator() {
  local simctl_json
  simctl_json="$(xcrun simctl list -j devices available devicetypes runtimes)"

  local device_id
  device_id="$(
    printf '%s' "$simctl_json" | /usr/bin/ruby -rjson -e '
      payload = JSON.parse(STDIN.read)
      override_name = ENV["SIMULATOR_NAME"].to_s.strip

      runtimes = payload.fetch("runtimes", []).select do |rt|
        rt["isAvailable"] == true && rt["name"].to_s.start_with?("iOS")
      end

      version_key = lambda do |rt|
        rt["version"].to_s.split(".").map(&:to_i)
      end

      runtime_by_id = {}
      runtimes.each { |rt| runtime_by_id[rt["identifier"]] = rt }

      preferred_models = [
        "iPhone 18 Pro",
        "iPhone 17",
        "iPhone 17 Pro",
        "iPhone 16 Pro",
        "iPhone 16",
        "iPhone 15",
        "iPhone 17e",
        "iPhone 16e"
      ]
      preferred_models.unshift(override_name) unless override_name.empty?

      candidates = []
      payload.fetch("devices", {}).each do |runtime_id, devices|
        rt = runtime_by_id[runtime_id]
        next unless rt
        devices.each do |dev|
          next unless dev["isAvailable"] == true
          name = dev["name"].to_s
          next unless name.start_with?("iPhone")
          candidates << {
            "udid" => dev["udid"],
            "name" => name,
            "state" => dev["state"].to_s,
            "version" => version_key.call(rt)
          }
        end
      end

      # Prefer models in priority order; tie-break by booted state then newest iOS version.
      best = nil
      preferred_models.each_with_index do |model, prio|
        matching = candidates.select { |c| c["name"] == model }
        next if matching.empty?
        best = matching.max_by do |c|
          [c["state"] == "Booted" ? 1 : 0, c["version"]]
        end
        break if best
      end

      if best.nil? && !candidates.empty?
        standard = candidates.reject { |c| c["name"].include?("Duo") }
        pool = standard.empty? ? candidates : standard
        best = pool.max_by do |c|
          [c["state"] == "Booted" ? 1 : 0, c["version"]]
        end
      end

      puts(best["udid"]) if best
    '
  )"

  if [[ -n "$device_id" ]]; then
    echo "$device_id"
    return 0
  fi

  # No pre-created iPhone simulator exists (e.g. fresh CI image): create one.
  local created_id
  created_id="$(
    printf '%s' "$simctl_json" | /usr/bin/ruby -rjson -e '
      payload = JSON.parse(STDIN.read)
      override_name = ENV["SIMULATOR_NAME"].to_s.strip
      preferred_models = [
        "iPhone 17",
        "iPhone 16 Pro",
        "iPhone 16",
        "iPhone 15",
        "iPhone 18 Pro",
        "iPhone 16e"
      ]
      preferred_models.unshift(override_name) unless override_name.empty?

      devicetypes = payload.fetch("devicetypes", [])
      runtimes = payload.fetch("runtimes", []).select do |rt|
        rt["isAvailable"] == true && rt["name"].to_s.start_with?("iOS")
      end.sort_by { |rt| rt["version"].to_s.split(".").map(&:to_i) }.reverse

      runtimes.each do |rt|
        supported = Array(rt["supportedDeviceTypes"]).map { |d| d["identifier"] }
        preferred_models.each do |model|
          dt = devicetypes.find { |item| item["name"] == model }
          next unless dt && dt["identifier"]
          next if !supported.empty? && !supported.include?(dt["identifier"])
          puts "#{model}\t#{dt["identifier"]}\t#{rt["identifier"]}"
          exit 0
        end
      end
    '
  )"

  if [[ -z "$created_id" ]]; then
    echo "Error: No compatible iPhone simulator device type/runtime found." >&2
    exit 1
  fi

  local model_name type_id runtime_id
  IFS=$'\t' read -r model_name type_id runtime_id <<< "$created_id"
  xcrun simctl create "Shirayuki Screenshots ${model_name}" "$type_id" "$runtime_id"
}

started_at="$(date +%s)"
select_developer_dir
xcodebuild -version

SIMULATOR_ID="$(pick_or_create_simulator)"
echo "Using simulator: $SIMULATOR_ID"

WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/shirayuki-screenshots.XXXXXX")"
RESULT_BUNDLE="$WORK_TMP/Screenshots.xcresult"
EXPORT_DIR="$WORK_TMP/attachments"
OWNED_DERIVED_DATA=0
if [[ -n "${DERIVED_DATA_PATH:-}" ]]; then
  DERIVED_DATA="$DERIVED_DATA_PATH"
else
  DERIVED_DATA="$WORK_TMP/DerivedData"
  OWNED_DERIVED_DATA=1
fi

cleanup() {
  if [[ -n "${SIMULATOR_ID:-}" ]]; then
    xcrun simctl status_bar "$SIMULATOR_ID" clear >/dev/null 2>&1 || true
    xcrun simctl shutdown "$SIMULATOR_ID" >/dev/null 2>&1 || true
  fi
  killall -9 Simulator DTServiceHub >/dev/null 2>&1 || true
  rm -rf "$WORK_TMP"
}
trap cleanup EXIT

xcodebuild \
  -project "$REPO_ROOT/Shirayuki.xcodeproj" \
  -scheme Shirayuki \
  -configuration Debug \
  -destination "platform=iOS Simulator,arch=arm64,id=$SIMULATOR_ID" \
  -derivedDataPath "$DERIVED_DATA" \
  -only-testing:ShirayukiUITests/ScreenshotCaptureUITests/testCaptureShowcaseScreenshots \
  -quiet \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  COMPILER_INDEX_STORE_ENABLE=NO \
  ENABLE_PREVIEWS=NO \
  DEBUG_INFORMATION_FORMAT=dwarf \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  build-for-testing

xcrun simctl boot "$SIMULATOR_ID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$SIMULATOR_ID" -b

# Deterministic status bar and appearance for clean README screenshots.
xcrun simctl ui "$SIMULATOR_ID" appearance "$SCREENSHOT_THEME" >/dev/null 2>&1 || true
xcrun simctl status_bar "$SIMULATOR_ID" override \
  --time "9:41" \
  --dataNetwork wifi \
  --wifiMode active \
  --wifiBars 3 \
  --cellularMode active \
  --cellularBars 4 \
  --batteryState charged \
  --batteryLevel 100 >/dev/null 2>&1 || true

rm -rf "$RESULT_BUNDLE" "$EXPORT_DIR"
mkdir -p "$EXPORT_DIR" "$OUTPUT_DIR"

TEST_RUNNER_SHIRAYUKI_SCREENSHOT_MOCK=1 \
TEST_RUNNER_SHIRAYUKI_SCREENSHOT_THEME="$SCREENSHOT_THEME" \
TEST_RUNNER_SHIRAYUKI_SCREENSHOT_LANGUAGE="$SCREENSHOT_LANGUAGE" \
xcodebuild \
  -project "$REPO_ROOT/Shirayuki.xcodeproj" \
  -scheme Shirayuki \
  -configuration Debug \
  -destination "platform=iOS Simulator,arch=arm64,id=$SIMULATOR_ID" \
  -derivedDataPath "$DERIVED_DATA" \
  -resultBundlePath "$RESULT_BUNDLE" \
  -only-testing:ShirayukiUITests/ScreenshotCaptureUITests/testCaptureShowcaseScreenshots \
  -parallel-testing-enabled NO \
  -quiet \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  test-without-building

xcrun xcresulttool export attachments \
  --path "$RESULT_BUNDLE" \
  --output-path "$EXPORT_DIR"

if [[ ! -f "$EXPORT_DIR/manifest.json" ]]; then
  echo "Error: xcresulttool did not produce manifest.json in $EXPORT_DIR" >&2
  exit 1
fi

/usr/bin/ruby -rjson -rfileutils -e '
  manifest_path, export_dir, output_dir, *expected = ARGV
  manifest = JSON.parse(File.read(manifest_path))

  entries = []
  collect = lambda do |node|
    case node
    when Array
      node.each { |item| collect.call(item) }
    when Hash
      if node["exportedFileName"] && node["suggestedHumanReadableName"]
        entries << node
      end
      node.each_value { |val| collect.call(val) }
    end
  end
  collect.call(manifest)

  expected.each do |filename|
    stem = File.basename(filename, File.extname(filename))
    match = entries.find do |entry|
      human = entry["suggestedHumanReadableName"].to_s
      human == filename || human.start_with?("#{filename}_") || human.start_with?("#{stem}_") || human == stem
    end

    unless match
      available = entries.map { |e| "#{e["suggestedHumanReadableName"]} -> #{e["exportedFileName"]}" }
      abort("Missing expected screenshot #{filename}. Available attachments: #{available.inspect}")
    end

    src = File.join(export_dir, match["exportedFileName"])
    abort("Exported attachment missing at #{src}") unless File.file?(src)

    dst = File.join(output_dir, filename)
    FileUtils.cp(src, dst)
  end
' "$EXPORT_DIR/manifest.json" "$EXPORT_DIR" "$OUTPUT_DIR" "${EXPECTED_FILES[@]}"

echo ""
echo "Captured screenshots:"
for filename in "${EXPECTED_FILES[@]}"; do
  filepath="$OUTPUT_DIR/$filename"
  if [[ ! -s "$filepath" ]]; then
    echo "Error: Missing or empty output file: $filepath" >&2
    exit 1
  fi
  if ! /usr/bin/file "$filepath" | grep -q "PNG image data"; then
    echo "Error: Not a valid PNG image: $filepath" >&2
    exit 1
  fi
  dims="$(/usr/bin/sips -g pixelWidth -g pixelHeight "$filepath" 2>/dev/null | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{printf "%sx%s", w, h}')"
  size_human="$(/bin/ls -lh "$filepath" | awk '{print $5}')"
  echo "  - $filepath (${dims}, ${size_human})"
done

finished_at="$(date +%s)"
echo ""
echo "Done in $((finished_at - started_at))s."
