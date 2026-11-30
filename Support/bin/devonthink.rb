# frozen_string_literal: true

require "cgi"
require "fileutils"
require "json"
require_relative "mime_names"

module DEVONthink
  DEFAULTS = {
    rules: {
      filename_reject!: /\.(?:asc|msg|p7s)\z|signature|encrypted|openpgp/i,
      mime_reject!: /pgp-encrypted/i,
      mime_select!: /application/i
    },
    delete_duplicate_record: true,
    move_to_trash: true
  }.freeze

  CONFIG_DIR = File.expand_path("~/Library/Application Support/MailMate/DEVONthink Attachments Config")
  CONFIG_PATH = "#{CONFIG_DIR}/rules.rb"

  class << self
    def load_config(path = CONFIG_PATH)
      config = { rules: DEFAULTS[:rules].dup }
      config[:delete_duplicate_record] = DEFAULTS[:delete_duplicate_record]
      config[:move_to_trash] = DEFAULTS[:move_to_trash]

      if File.exist?(path)
        user = eval(File.read(path)) # rubocop:disable Security/Eval
        config[:rules].merge!(user[:rules]) if user[:rules]
        config[:delete_duplicate_record] = user[:delete_duplicate_record] if user.key?(:delete_duplicate_record)
        config[:move_to_trash] = user[:move_to_trash] if user.key?(:move_to_trash)
      end

      config
    end

    def parse_attachments(mm_files_json, message_id)
      message_url = "message://%3c#{CGI.escape(message_id)}%3e"
      JSON.parse(mm_files_json.to_s.strip.empty? ? "[]" : mm_files_json, symbolize_names: true).map do |f|
        {
          filepath: f[:filePath],
          filename: File.basename(f[:filePath]),
          mime: f[:MIME],
          url: message_url
        }
      end
    end

    # MailMate names the parts of encrypted messages "Attachment.pdf"; replace
    # such generic names with the original ones from the raw message, matched in
    # order by MIME type, falling back to the file extension (MailMate may report
    # application/octet-stream where the part says application/pdf).
    def restore_filenames(attachments, raw_message)
      return attachments unless attachments.any? { |a| generic_filename?(a[:filename]) }

      available = MimeNames.attachments(raw_message).select { |p| p[:filename] && !p[:filename].empty? }
      attachments.each do |a|
        next unless generic_filename?(a[:filename])

        index = available.index { |p| p[:mime].casecmp?(a[:mime].to_s) }
        index ||= available.index { |p| same_extension?(p[:filename], a[:filename]) }
        next unless index

        a[:filename] = available.delete_at(index)[:filename]
      end
    end

    def same_extension?(name, other)
      extension = File.extname(name.to_s)
      !extension.empty? && extension.casecmp?(File.extname(other.to_s))
    end

    def generic_filename?(filename)
      File.basename(filename.to_s, ".*").match?(/\Aattachment(?:[ _-]?\d+)?\z/i)
    end

    # Copies attachments whose name differs from their file on disk into dir, so
    # DEVONthink imports them under the right filename.
    def stage_files(attachments, dir)
      attachments.each do |a|
        next if a[:filename] == File.basename(a[:filepath])

        target = unique_path(dir, a[:filename])
        FileUtils.cp(a[:filepath], target)
        a[:filepath] = target
      end
    end

    # "Invoice.pdf", then "Invoice 2.pdf", "Invoice 3.pdf", ...
    def unique_path(dir, filename)
      base = File.basename(filename, ".*")
      extension = File.extname(filename)
      target = File.join(dir, filename)
      counter = 1
      while File.exist?(target)
        counter += 1
        target = File.join(dir, "#{base} #{counter}#{extension}")
      end
      target
    end

    def apply_rules(attachments, rules)
      rules.each do |key, pattern|
        method_name, attribute = key.to_s.split("_").reverse.map(&:to_sym)
        attachments.send(method_name) { |a| a[attribute].match?(pattern) }
      end
      attachments
    end

    def transform_for_applescript(attachments)
      attachments.map do |a|
        {
          devonthinkFilepath: a[:filepath],
          devonthinkFilename: a[:filename],
          mime: a[:mime],
          url: a[:url]
        }
      end
    end

    # Writes the attachment list to a file the AppleScript reads, so filenames
    # never have to be escaped into the script source.
    def write_json(attachments, dir)
      path = File.join(dir, "attachments.json")
      File.write(path, JSON.generate(attachments))
      path
    end

    # Quotes a string as an AppleScript string literal.
    def applescript_string(value)
      %("#{value.to_s.gsub(/[\\"]/) { |c| "\\#{c}" }}")
    end

    def build_substitutions(attachments, config, json_path)
      {
        "DEVONTHINK_DELETE_DUPLICATE_RECORD" => config[:delete_duplicate_record].to_s,
        "DEVONTHINK_JSON_PATH" => applescript_string(json_path),
        "DEVONTHINK_MOVE_TO_TRASH" => config[:move_to_trash].to_s,
        "DEVONTHINK_URL" => attachments.first[:url]
      }
    end

    def build_applescript(substitutions)
      template = File.read("#{__dir__}/devonthink.applescript")
      template.gsub(/DEVONTHINK_\w+/, substitutions)
    end
  end
end
