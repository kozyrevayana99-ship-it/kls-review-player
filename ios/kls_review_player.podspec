Pod::Spec.new do |s|
  s.name             = 'kls_review_player'
  s.version          = '0.1.0'
  s.summary          = 'KLS technique review player'
  s.description      = 'Independent AVPlayer and frame capture for KLS reviews.'
  s.homepage         = 'https://kls-sport.ru'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'KLS' => 'KLS' }
  s.source           = { :path => '.' }
  s.source_files = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.swift_version = '5.0'
  s.frameworks = 'AVFoundation', 'CoreImage', 'CoreVideo', 'UIKit'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
