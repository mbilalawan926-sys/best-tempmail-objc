Pod::Spec.new do |s|
  s.name             = 'BestTempMailObjC'
  s.version          = '1.0.0'
  s.summary          = 'Disposable email inboxes for automated tests.'
  s.description      = 'Create a real address, wait for the signup email, and get the verification code or the link to click. Server-side search, webhook signature checks. No dependencies.'
  s.homepage         = 'https://best-tempmail.com/api'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = 'best-tempmail.com'
  s.source           = { :git => 'https://github.com/mbilalawan926-sys/best-tempmail-objc.git', :tag => "v#{s.version}" }
  s.ios.deployment_target = '13.0'
  s.osx.deployment_target = '10.15'
  s.tvos.deployment_target = '13.0'
  s.watchos.deployment_target = '6.0'
  s.source_files        = 'Sources/BestTempMailObjC/**/*.{h,m}'
  s.public_header_files = 'Sources/BestTempMailObjC/include/*.h'
  s.requires_arc        = true
end
