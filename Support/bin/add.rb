#!/usr/bin/env ruby
# frozen_string_literal: true

require "tmpdir"
require_relative "devonthink"

config = DEVONthink.load_config
raw_message = $stdin.tty? ? "" : $stdin.binmode.read
attachments = DEVONthink.parse_attachments(ENV.fetch("MM_FILES", "[]"), ENV.fetch("MM_MESSAGE_ID"))
attachments = DEVONthink.restore_filenames(attachments, raw_message)
attachments = DEVONthink.apply_rules(attachments, config[:rules])

exit 0 if attachments.empty?

Dir.mktmpdir("devonthink-attachments") do |dir|
  DEVONthink.stage_files(attachments, dir)
  transformed = DEVONthink.transform_for_applescript(attachments)
  json_path = DEVONthink.write_json(transformed, dir)
  substitutions = DEVONthink.build_substitutions(transformed, config, json_path)
  apple_script = DEVONthink.build_applescript(substitutions)

  system("osascript", "-e", apple_script)
end
