# Podfile helper for better_chromium_cef.
#
# Usage (macos/Podfile):
#
#   platform :osx, '13.0'
#   ...
#   post_install do |installer|
#     installer.pods_project.targets.each do |target|
#       flutter_additional_macos_build_settings(target)
#     end
#     require File.expand_path(
#       'Flutter/ephemeral/.symlinks/plugins/better_chromium_cef/macos/better_chromium_cef.rb',
#       __dir__)
#     BetterChromiumCef.post_install(installer)
#   end
#
# It adds a build phase to the app target that embeds the Chromium Embedded
# Framework and its helper apps, disables Xcode's user-script sandbox for that
# target (the phase writes into the app bundle) and raises the deployment
# target to macOS 13.0 when it is lower.
module BetterChromiumCef
  PHASE_NAME = '[better_chromium_cef] Embed Chromium Embedded Framework'.freeze
  SCRIPT = '"${PROJECT_DIR}/Flutter/ephemeral/.symlinks/plugins/better_chromium_cef/macos/scripts/bcef_embed.sh"'.freeze
  MIN_MACOS = '13.0'.freeze

  def self.post_install(installer)
    installer.aggregate_targets.each do |aggregate|
      project = aggregate.user_project
      next if project.nil?

      changed = false
      aggregate.user_targets.each do |target|
        next unless target.respond_to?(:product_type) &&
                    target.product_type == 'com.apple.product-type.application'

        phase = target.shell_script_build_phases.find { |p| p.name == PHASE_NAME }
        if phase.nil?
          phase = target.new_shell_script_build_phase(PHASE_NAME)
          changed = true
        end
        if phase.shell_script != SCRIPT
          phase.shell_script = SCRIPT
          changed = true
        end
        if phase.respond_to?(:always_out_of_date) && phase.always_out_of_date != '1'
          phase.always_out_of_date = '1'
          changed = true
        end

        target.build_configurations.each do |config|
          settings = config.build_settings
          if settings['ENABLE_USER_SCRIPT_SANDBOXING'] != 'NO'
            settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'NO'
            changed = true
          end
          current = settings['MACOSX_DEPLOYMENT_TARGET']
          if current.nil? || Gem::Version.new(current) < Gem::Version.new(MIN_MACOS)
            settings['MACOSX_DEPLOYMENT_TARGET'] = MIN_MACOS
            changed = true
          end
        end
      end
      if changed
        project.save
        Pod::UI.puts '[better_chromium_cef] Updated Runner.xcodeproj (embed phase, script sandbox, macOS 13.0)'
      end
    end
  end
end
