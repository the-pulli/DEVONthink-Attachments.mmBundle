#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../Support/bin/devonthink"

class DEVONthinkTest < Minitest::Test
  def test_defaults_exist
    assert_kind_of Hash, DEVONthink::DEFAULTS
    assert_kind_of Hash, DEVONthink::DEFAULTS[:rules]
    assert DEVONthink::DEFAULTS[:delete_duplicate_record]
    assert DEVONthink::DEFAULTS[:move_to_trash]
  end

  def test_parse_attachments
    mm_files = '[{"filePath":"/tmp/test.pdf","MIME":"application/pdf"}]'
    message_id = "abc123@example.com"

    result = DEVONthink.parse_attachments(mm_files, message_id)

    assert_equal 1, result.length
    assert_equal "/tmp/test.pdf", result[0][:filepath]
    assert_equal "test.pdf", result[0][:filename]
    assert_equal "application/pdf", result[0][:mime]
    assert_includes result[0][:url], "message://"
    assert_includes result[0][:url], "abc123"
  end

  def test_parse_attachments_multiple
    mm_files = '[{"filePath":"/tmp/a.pdf","MIME":"application/pdf"},{"filePath":"/tmp/b.doc","MIME":"application/msword"}]'

    result = DEVONthink.parse_attachments(mm_files, "test@example.com")

    assert_equal 2, result.length
    assert_equal "a.pdf", result[0][:filename]
    assert_equal "b.doc", result[1][:filename]
  end

  def test_apply_rules_reject_by_filename
    attachments = [
      { filename: "document.pdf", mime: "application/pdf" },
      { filename: "signature.png", mime: "image/png" },
      { filename: "encrypted.p7m", mime: "application/pkcs7-mime" }
    ]
    rules = { filename_reject!: /signature|encrypted/i }

    result = DEVONthink.apply_rules(attachments, rules)

    assert_equal 1, result.length
    assert_equal "document.pdf", result[0][:filename]
  end

  def test_apply_rules_select_by_mime
    attachments = [
      { filename: "doc.pdf", mime: "application/pdf" },
      { filename: "image.png", mime: "image/png" },
      { filename: "text.txt", mime: "text/plain" }
    ]
    rules = { mime_select!: /application/i }

    result = DEVONthink.apply_rules(attachments, rules)

    assert_equal 1, result.length
    assert_equal "application/pdf", result[0][:mime]
  end

  def test_apply_rules_combined
    attachments = [
      { filename: "invoice.pdf", mime: "application/pdf" },
      { filename: "signature.pdf", mime: "application/pdf" },
      { filename: "photo.jpg", mime: "image/jpeg" }
    ]
    rules = {
      filename_reject!: /signature/i,
      mime_select!: /application/i
    }

    result = DEVONthink.apply_rules(attachments, rules)

    assert_equal 1, result.length
    assert_equal "invoice.pdf", result[0][:filename]
  end

  def test_apply_rules_empty_result
    attachments = [
      { filename: "signature.png", mime: "image/png" }
    ]
    rules = { mime_select!: /application/i }

    result = DEVONthink.apply_rules(attachments, rules)

    assert_empty result
  end

  def test_transform_for_applescript
    attachments = [
      { filepath: "/tmp/test.pdf", filename: "test.pdf", mime: "application/pdf", url: "message://123" }
    ]

    result = DEVONthink.transform_for_applescript(attachments)

    assert_equal "/tmp/test.pdf", result[0][:devonthinkFilepath]
    assert_equal "test.pdf", result[0][:devonthinkFilename]
    assert_equal "application/pdf", result[0][:mime]
    assert_equal "message://123", result[0][:url]
  end

  def test_build_substitutions
    attachments = [{ url: "message://test123" }]
    config = { delete_duplicate_record: true, move_to_trash: false }

    result = DEVONthink.build_substitutions(attachments, config, "/tmp/x/attachments.json")

    assert_equal "true", result["DEVONTHINK_DELETE_DUPLICATE_RECORD"]
    assert_equal "false", result["DEVONTHINK_MOVE_TO_TRASH"]
    assert_equal "message://test123", result["DEVONTHINK_URL"]
    assert_equal '"/tmp/x/attachments.json"', result["DEVONTHINK_JSON_PATH"]
  end

  def test_applescript_string_round_trips_special_characters
    value = %(Preis "#{"\#{"}1}" \\ Ärger.pdf)

    out, status = Open3.capture2("osascript", "-e", "return #{DEVONthink.applescript_string(value)}")

    assert status.success?
    assert_equal value, out.chomp
  end

  def test_applescript_reads_attachments_from_json_file
    filename = %(Preis #{"\#{"}1} "Ärger".pdf)
    template = File.read(File.expand_path("../Support/bin/devonthink.applescript", __dir__))
    handlers = template[/\A.*?end readJSONFile\n/m]

    Dir.mktmpdir do |dir|
      path = DEVONthink.write_json([{ devonthinkFilename: filename }], dir)
      script = "#{handlers}\nreturn devonthinkFilename of item 1 of my readJSONFile(#{DEVONthink.applescript_string(path)})"

      out, status = Open3.capture2("osascript", "-e", script)

      assert status.success?
      assert_equal filename, out.chomp
    end
  end

  def test_parse_attachments_handles_missing_files
    assert_empty DEVONthink.parse_attachments("", "id@example.com")
    assert_empty DEVONthink.parse_attachments(nil, "id@example.com")
  end

  def test_load_config_returns_defaults_when_no_user_config
    config = DEVONthink.load_config("/nonexistent/rules.rb")

    assert_equal DEVONthink::DEFAULTS[:delete_duplicate_record], config[:delete_duplicate_record]
    assert_equal DEVONthink::DEFAULTS[:move_to_trash], config[:move_to_trash]
    assert_equal DEVONthink::DEFAULTS[:rules].keys.sort, config[:rules].keys.sort
  end

  def test_load_config_merges_user_config
    Dir.mktmpdir do |dir|
      path = File.join(dir, "rules.rb")
      File.write(path, "{ rules: { filename_reject!: /custom/i }, move_to_trash: false }")

      config = DEVONthink.load_config(path)

      assert_equal(/custom/i, config[:rules][:filename_reject!])
      assert_equal DEVONthink::DEFAULTS[:rules][:mime_select!], config[:rules][:mime_select!]
      assert_equal false, config[:move_to_trash]
      assert_equal true, config[:delete_duplicate_record]
    end
  end

  def test_default_rules_reject_common_signatures
    attachments = [
      { filename: "invoice.pdf", mime: "application/pdf" },
      { filename: "smime.p7s", mime: "application/pkcs7-signature" },
      { filename: "signature.asc", mime: "application/pgp-signature" },
      { filename: "encrypted.msg", mime: "application/vnd.ms-outlook" }
    ]

    result = DEVONthink.apply_rules(attachments.dup, DEVONthink::DEFAULTS[:rules])

    assert_equal 1, result.length
    assert_equal "invoice.pdf", result[0][:filename]
  end

  def test_default_rules_keep_names_containing_asc_or_msg
    attachments = %w[Rechnung_Pascal.pdf Mascot.pdf Gesamtmsg.pdf].map { |n| { filename: n, mime: "application/pdf" } }

    result = DEVONthink.apply_rules(attachments, DEVONthink::DEFAULTS[:rules])

    assert_equal %w[Rechnung_Pascal.pdf Mascot.pdf Gesamtmsg.pdf], result.map { |a| a[:filename] }
  end

  def test_default_rules_reject_signature_extensions
    attachments = %w[msg.asc smime.p7s Mail.MSG].map { |n| { filename: n, mime: "application/octet-stream" } }

    assert_empty DEVONthink.apply_rules(attachments, DEVONthink::DEFAULTS[:rules])
  end
end
