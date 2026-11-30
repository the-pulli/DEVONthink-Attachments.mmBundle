#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../Support/bin/devonthink"

class MimeNamesTest < Minitest::Test
  RAW = <<~EML.gsub("\n", "\r\n")
    From: a@example.com
    Content-Type: multipart/mixed; boundary="outer"

    --outer
    Content-Type: text/plain; charset=utf-8

    Hello
    --outer
    Content-Disposition: attachment;
     filename="BESTELLUNG_2433924.pdf"
    Content-Type: application/pdf

    JVBERi0=
    --outer
    Content-Type: application/pdf; name="=?UTF-8?B?UmVjaG51bmcgw4RyZ2VyLnBkZg==?="
    Content-Disposition: attachment

    JVBERi0=
    --outer
    Content-Type: image/png
    Content-Disposition: attachment; filename*=UTF-8''Bild%20%C3%BC.png

    iVBO
    --outer--
  EML

  def test_extracts_filenames_in_order
    parts = MimeNames.attachments(RAW)

    assert_equal ["BESTELLUNG_2433924.pdf", "Rechnung Ärger.pdf", "Bild ü.png"], parts.map { |p| p[:filename] }
    assert_equal %w[application/pdf application/pdf image/png], parts.map { |p| p[:mime] }
  end

  def test_rfc2231_continuations
    _, params = MimeNames.parse_header(%(attachment; filename*0*=UTF-8''Gro%C3%9F; filename*1="e Datei.pdf"))

    assert_equal "Große Datei.pdf", params["filename"]
  end

  def test_garbage_returns_empty
    assert_empty MimeNames.attachments("")
    assert_empty MimeNames.attachments(nil)
  end

  def test_restore_filenames_replaces_generic_names_by_mime_order
    attachments = [
      { filepath: "/tmp/x/Attachment.pdf", filename: "Attachment.pdf", mime: "application/pdf" },
      { filepath: "/tmp/y/Attachment 2.pdf", filename: "Attachment 2.pdf", mime: "application/pdf" },
      { filepath: "/tmp/z/keep.png", filename: "keep.png", mime: "image/png" }
    ]

    result = DEVONthink.restore_filenames(attachments, RAW)

    assert_equal ["BESTELLUNG_2433924.pdf", "Rechnung Ärger.pdf", "keep.png"], result.map { |a| a[:filename] }
  end

  def test_restore_filenames_keeps_generic_name_without_match
    attachments = [{ filepath: "/tmp/Attachment.zip", filename: "Attachment.zip", mime: "application/zip" }]

    assert_equal "Attachment.zip", DEVONthink.restore_filenames(attachments, RAW)[0][:filename]
  end

  def test_reads_filenames_from_opaque_signed_smime
    raw = File.binread(File.expand_path("fixtures/smime_signed.eml", __dir__))

    assert_equal [{ mime: "application/pdf", filename: "Rechnung.pdf" }], MimeNames.attachments(raw)
  end

  def test_reads_filenames_from_encrypted_smime
    raw = <<~EML.gsub("\n", "\r\n")
      Content-Type: application/pkcs7-mime; smime-type=enveloped-data; name="smime.p7m"
      Content-Transfer-Encoding: base64

      ZW5jcnlwdGVk
    EML
    inner = "Content-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"Vertrag.pdf\"\r\n\r\nJVBERi0=\r\n"
    received = nil
    original = MimeNames.method(:cms_decode)
    MimeNames.define_singleton_method(:cms_decode) { |der| received = der; inner }

    assert_equal ["Vertrag.pdf"], MimeNames.attachments(raw).map { |p| p[:filename] }
    assert_equal "encrypted", received
  ensure
    MimeNames.define_singleton_method(:cms_decode, original)
  end

  def test_undecodable_smime_yields_no_names
    raw = "Content-Type: application/pkcs7-mime; smime-type=enveloped-data\r\nContent-Transfer-Encoding: base64\r\n\r\nbm9wZQ==\r\n"

    assert_empty MimeNames.attachments(raw)
  end

  def test_restore_filenames_falls_back_to_extension
    attachments = [{ filepath: "/tmp/Attachment.png", filename: "Attachment.png", mime: "application/octet-stream" }]

    assert_equal "Bild ü.png", DEVONthink.restore_filenames(attachments, RAW)[0][:filename]
  end

  def test_stage_files_numbers_clashing_names
    Dir.mktmpdir do |dir|
      sources = %w[a b c].map do |sub|
        FileUtils.mkdir_p(File.join(dir, sub))
        File.join(dir, sub, "Attachment.pdf").tap { |path| File.write(path, sub) }
      end
      staging = File.join(dir, "staging")
      Dir.mkdir(staging)
      attachments = sources.map { |path| { filepath: path, filename: "Invoice.pdf" } }

      DEVONthink.stage_files(attachments, staging)

      assert_equal ["Invoice.pdf", "Invoice 2.pdf", "Invoice 3.pdf"], attachments.map { |a| File.basename(a[:filepath]) }
    end
  end

  def test_stage_files_copies_renamed_attachments
    Dir.mktmpdir do |dir|
      source = File.join(dir, "Attachment.pdf")
      File.write(source, "pdf")
      staging = File.join(dir, "staging")
      Dir.mkdir(staging)
      attachments = [{ filepath: source, filename: "Invoice.pdf" }]

      DEVONthink.stage_files(attachments, staging)

      assert_equal File.join(staging, "Invoice.pdf"), attachments[0][:filepath]
      assert_equal "pdf", File.read(attachments[0][:filepath])
    end
  end
end
