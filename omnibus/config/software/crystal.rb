CRYSTAL_VERSION = ENV['CRYSTAL_VERSION']
CRYSTAL_SHA1 = ENV['CRYSTAL_SHA1']
FIRST_RUN = ENV["FIRST_RUN"]
CRYSTAL_SRC = (ENV['CRYSTAL_SRC'] || "").strip

name "crystal"
default_version CRYSTAL_VERSION
skip_transitive_dependency_licensing true

if CRYSTAL_SRC.empty?
  source git: "https://github.com/crystal-lang/crystal"
else
  source git: CRYSTAL_SRC
end

dependency "pcre2"
dependency "bdw-gc"
dependency "llvm_bin" unless FIRST_RUN
dependency "libffi"

env = with_standard_compiler_flags(with_embedded_path(
  "LIBRARY_PATH" => "#{install_dir}/embedded/lib",
  "CRYSTAL_LIBRARY_PATH" => "#{install_dir}/embedded/lib",
))
env["CFLAGS"] << " -fPIC -arch arm64 -arch x86_64"
env["CPPFLAGS"] = env["CPPFLAGS"].gsub("-arch arm64 -arch x86_64", "")

unless FIRST_RUN
  llvm_bin = Omnibus::Software.load(project, "llvm_bin", nil)
end

output_path = "#{install_dir}/bin"
output_bin = "#{output_path}/crystal"

# The compiler finds the standard library and the embedded libraries relative
# to its own location, so it needs no wrapper script. The standard library is
# installed where the Makefile's default CRYSTAL_CONFIG_PATH expects it; the
# library path still differs from its default. The single quotes are part of
# the value: the Makefile passes it unquoted to the shell.
config_paths = %q(CRYSTAL_CONFIG_LIBRARY_PATH="'\$\$ORIGIN/../embedded/lib'")

if FIRST_RUN
  env["PATH"] = "#{project_dir}/deps:#{env["PATH"]}"
else
  env["PATH"] = "#{llvm_bin.project_dir}/bin:#{project_dir}/deps:#{env["PATH"]}"
end

if macos? || mac_os_x?
  env["CRYSTAL_PATH"] = "lib:/private/var/cache/omnibus/src/crystal/src"
else
  env["CRYSTAL_PATH"] = "lib:#{project_dir}/src"
end

build do
  if llvm_bin && !ChefUtils::VersionString.new(llvm_bin.version).satisfies?(">= 18.0")
    llvm_ext = "src/llvm/ext/llvm_ext.o"
  end

  command "git checkout #{CRYSTAL_SHA1}", cwd: project_dir

  mkdir "#{project_dir}/deps"
  make "deps", env: env if llvm_ext
  mkdir ".build"
  command "echo #{Dir.pwd}", env: env

  crflags = "--no-debug"

  # Older releases have the compiler in embedded/bin, behind a wrapper script
  # in bin.
  previous = "#{Dir.pwd}/crystal-#{ohai['os']}-x86_64"
  previous_bin = File.exist?("#{previous}/embedded/bin/crystal") ? "#{previous}/embedded/bin/crystal" : "#{previous}/bin/crystal"
  copy previous_bin, ".build/crystal"

  # Compile native
  native_target = "#{ohai['kernel']['machine']}-apple-macosx#{ENV["MACOSX_DEPLOYMENT_TARGET"]}"
  make "crystal stats=true release=true FLAGS=\"#{crflags}\" CRYSTAL_CONFIG_TARGET=#{native_target} #{config_paths} O=#{output_path}", env: env
  move output_bin, "#{output_bin}_#{ohai['kernel']['machine']}"

  # Clean up
  make "clean_cache clean", env: env

  # Restore native compiler w/ cross-compile support
  mkdir ".build"
  copy "#{output_bin}_#{ohai['kernel']['machine']}", ".build/crystal"

  # Cross-compile for other arch
  make "deps", env: env if llvm_ext

  other_machine = ohai['kernel']['machine'] == "x86_64" ? "arm64" : "x86_64"
  other_target = "#{other_machine}-apple-macosx#{ENV["MACOSX_DEPLOYMENT_TARGET"]}"
  make "crystal stats=true release=true target=#{other_target} FLAGS=\"#{crflags}\" CRYSTAL_CONFIG_TARGET=#{other_target} #{config_paths} O=#{output_path}", env: env

  command "clang #{output_path}/crystal.o -o #{output_bin}_#{other_machine} -target #{other_target} #{llvm_ext} `llvm-config --libs --system-libs --ldflags 2>/dev/null` -lstdc++ -lpcre2-8 -lgc -lpthread -liconv -ldl -v", env: env
  delete "#{output_path}/crystal.o"

  # Lipo them up
  command "lipo -create -output #{output_bin} #{output_bin}_x86_64 #{output_bin}_arm64"
  delete "#{output_bin}_x86_64"
  delete "#{output_bin}_arm64"

  block do
    raise "Could not build crystal" unless File.exist?(output_bin)

    if macos? || mac_os_x?
      otool_libs = `otool -L #{output_bin}`
      if otool_libs.include?("/usr/local/lib") || otool_libs.include?('/opt/homebrew/lib')
        raise "Found local libraries linked to the generated compiler:\n#{otool_libs}"
      end
    end
  end

  sync "#{project_dir}/src", "#{install_dir}/share/crystal/src"
  sync "#{project_dir}/etc", "#{install_dir}/etc"
  sync "#{project_dir}/samples", "#{install_dir}/samples"
end
