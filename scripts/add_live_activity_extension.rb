# Injects VEX Vortex native additions into the Xcode project.
#
# Run on macOS (CodeMagic pre-build step or locally):
#   ruby scripts/add_live_activity_extension.rb
#
# Idempotent — safe to run on every build. It:
#   1. Adds NativeBridge/LiveActivityManager/VexActivityAttributes/AppIntents
#      Swift files to the Runner target.
#   2. Points Runner at Runner/Runner.entitlements (App Group for Siri).
#   3. Creates the VexVortexWidgets widget-extension target (Live Activity /
#      Dynamic Island UI) and embeds it in Runner.
#
# Requires the 'xcodeproj' gem (ships with CocoaPods on CodeMagic machines).

require 'xcodeproj'

PROJECT_PATH = File.expand_path('../ios/Runner.xcodeproj', __dir__)
WIDGET_NAME = 'VexVortexWidgets'
WIDGET_BUNDLE_ID = 'com.vexvortex.vexVortex.VexVortexWidgets'
IOS_TARGET = '16.1'

project = Xcodeproj::Project.open(PROJECT_PATH)
runner = project.targets.find { |t| t.name == 'Runner' }
abort 'Runner target not found' unless runner

# ---------------------------------------------------------------------------
# 1. New Swift files in the Runner target.
# ---------------------------------------------------------------------------
runner_group = project.main_group['Runner']
runner_sources = %w[
  NativeBridge.swift
  LiveActivityManager.swift
  VexActivityAttributes.swift
  AppIntents.swift
]

runner_sources.each do |name|
  next if runner_group.files.any? { |f| f.path == name }

  file_ref = runner_group.new_reference(name)
  runner.source_build_phase.add_file_reference(file_ref, true)
  puts "Added #{name} to Runner target"
end

# ---------------------------------------------------------------------------
# 2. Runner entitlements (App Group).
# ---------------------------------------------------------------------------
runner.build_configurations.each do |config|
  config.build_settings['CODE_SIGN_ENTITLEMENTS'] ||= 'Runner/Runner.entitlements'
end

# ---------------------------------------------------------------------------
# 3. Widget extension target.
# ---------------------------------------------------------------------------
if project.targets.any? { |t| t.name == WIDGET_NAME }
  puts "#{WIDGET_NAME} target already present — skipping creation"
else
  widget = project.new_target(:app_extension, WIDGET_NAME, :ios, IOS_TARGET)

  # xcodeproj's new_target only creates Debug/Release configurations; Flutter
  # projects also have Profile. Mirror any missing project configuration so
  # every xcodebuild invocation resolves a real config for this target.
  release_config = widget.build_configurations.find { |c| c.name == 'Release' }
  project.build_configurations.each do |proj_config|
    next if widget.build_configurations.any? { |c| c.name == proj_config.name }

    config = project.new(Xcodeproj::Project::Object::XCBuildConfiguration)
    config.name = proj_config.name
    config.build_settings = (release_config&.build_settings || {}).dup
    widget.build_configuration_list.build_configurations << config
  end

  widget_group = project.main_group.find_subpath(WIDGET_NAME, true)
  widget_group.set_source_tree('<group>')
  widget_group.set_path(WIDGET_NAME)

  %w[VexVortexWidgetsBundle.swift VexLiveActivityWidget.swift].each do |name|
    ref = widget_group.new_reference(name)
    widget.source_build_phase.add_file_reference(ref, true)
  end

  # The shared ActivityAttributes definition compiles into BOTH targets.
  shared_ref = runner_group.files.find { |f| f.path == 'VexActivityAttributes.swift' }
  widget.source_build_phase.add_file_reference(shared_ref, true) if shared_ref

  widget.build_configurations.each do |config|
    bs = config.build_settings
    # xcodeproj does not seed PRODUCT_NAME; without it the appex builds as
    # '.appex' (empty basename) and Xcode fails with "Multiple commands
    # produce ... .appex" during build-graph construction.
    bs['PRODUCT_NAME'] = WIDGET_NAME
    bs['LD_RUNPATH_SEARCH_PATHS'] =
      ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks']
    bs['PRODUCT_BUNDLE_IDENTIFIER'] = WIDGET_BUNDLE_ID
    bs['INFOPLIST_FILE'] = "#{WIDGET_NAME}/Info.plist"
    bs['CODE_SIGN_ENTITLEMENTS'] = "#{WIDGET_NAME}/#{WIDGET_NAME}.entitlements"
    bs['SWIFT_VERSION'] = '5.0'
    bs['IPHONEOS_DEPLOYMENT_TARGET'] = IOS_TARGET
    bs['TARGETED_DEVICE_FAMILY'] = '1,2'
    bs['GENERATE_INFOPLIST_FILE'] = 'NO'
    bs['CURRENT_PROJECT_VERSION'] = '1'
    bs['MARKETING_VERSION'] = '1.0.0'
    bs['SKIP_INSTALL'] = 'YES'
  end

  runner.add_dependency(widget)

  embed = runner.copy_files_build_phases.find { |p| p.name == 'Embed Foundation Extensions' }
  unless embed
    embed = runner.new_copy_files_build_phase('Embed Foundation Extensions')
    embed.dst_subfolder_spec = '13' # PlugIns
  end
  build_file = embed.add_file_reference(widget.product_reference)
  build_file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }

  puts "Created #{WIDGET_NAME} extension target and embedded it in Runner"
end

# ---------------------------------------------------------------------------
# 4. Phase order: the appex embed must run BEFORE Flutter's "Thin Binary"
#    script phase. A new copy-files phase is appended last (after Thin
#    Binary), and Xcode's build graph then reports a dependency cycle
#    (Thin Binary reads Runner.app ↔ the PlugIns copy writes into it).
#    Per Flutter's app-extension docs, Embed Foundation Extensions must
#    precede Thin Binary.
# ---------------------------------------------------------------------------
embed = runner.copy_files_build_phases.find { |p| p.name == 'Embed Foundation Extensions' }
thin = runner.shell_script_build_phases.find { |p| p.name == 'Thin Binary' }
if embed && thin
  phases = runner.build_phases
  if phases.index(embed) > phases.index(thin)
    phases.delete(embed)
    phases.insert(phases.index(thin), embed)
    puts 'Moved Embed Foundation Extensions before Thin Binary'
  end
end

project.save
puts 'Xcode project updated.'
