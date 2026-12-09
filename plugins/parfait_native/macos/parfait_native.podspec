Pod::Spec.new do |s|
  s.name             = 'parfait_native'
  s.version          = '0.1.0'
  s.summary          = 'Unified Flutter FFI plugin for Parfait.'
  s.description      = <<-DESC
Unified Flutter FFI plugin bundling parfait-core and the transitional MIT rhttp ECH transport into one static library.
                       DESC
  s.homepage         = 'https://github.com/Lopution/Parfait'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Parfait' => 'noreply@github.com' }

  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'FlutterMacOS'
  s.platform         = :osx, '10.11'
  s.swift_version    = '5.0'

  s.script_phase = {
    :name => 'Build Rust library',
    :script => 'sh "$PODS_TARGET_SRCROOT/../cargokit/build_pod.sh" ../../../rust/crates/parfait-ffi parfait_native',
    :execution_position => :before_compile,
    :input_files => ['${BUILT_PRODUCTS_DIR}/cargokit_phony'],
    :output_files => ["${BUILT_PRODUCTS_DIR}/libparfait_native.a"],
  }
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'OTHER_LDFLAGS' => '-force_load ${BUILT_PRODUCTS_DIR}/libparfait_native.a',
  }
end
