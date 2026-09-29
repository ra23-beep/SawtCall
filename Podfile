platform :ios, '15.0'

target 'SawtCall' do
  use_frameworks!

  # Tencent Cloud LiteAV SDK (TRTC) — the audio engine
  pod 'TXLiteAVSDK_TRTC', '13.5.21355'
  # Tencent Cloud Chat SDK — friends list + call signaling (invite / accept / reject)
  pod 'TXIMSDK_Plus_iOS_XCFramework', '9.1.7818'
end

# Screen sharing (ReplayKit Broadcast Upload Extension)
target 'SawtScreen' do
  use_frameworks!
  pod 'TXLiteAVSDK_TRTC/ReplayKitExt', '13.5.21355'
end

post_install do |installer|
  installer.pods_project.targets.each do |t|
    t.build_configurations.each do |c|
      c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
    end
  end
end
