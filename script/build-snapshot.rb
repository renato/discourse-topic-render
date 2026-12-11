# frozen_string_literal: true

# Run with the matched Discourse image, Ruby, libv8 and MiniRacer.
require "mini_racer"
MiniRacer::Platform.set_flags!(:single_threaded)
bundle, output = ARGV
snapshot = MiniRacer::Snapshot.new(File.read(bundle))
File.binwrite(output, snapshot.dump)
