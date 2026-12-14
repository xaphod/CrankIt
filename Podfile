# Xcode 27 builds nothing below iOS 15.
platform :ios, '15.0'

target 'DenonVolume' do
  # Comment the next line if you don't want to use dynamic frameworks
  use_frameworks!

  # Pods for DenonVolume
  pod 'XMLCoder'

  # GOOG
  pod 'Firebase'
  pod 'Firebase/Crashlytics'

  target 'DenonVolumeTests' do
    inherit! :search_paths
  end
end

post_install do |installer|
  # Some pods still declare iOS 9-12, which Xcode 27 refuses to build.
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      if config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'].to_f < 15.0
        config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
      end
    end
  end
end
