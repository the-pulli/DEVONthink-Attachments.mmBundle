# frozen_string_literal: true

require "cgi"
require "open3"

# Extracts the original attachment filenames from a raw RFC 822 message.
#
# MailMate writes the parts of a PGP/MIME-encrypted message (e.g. mailbox.org
# Guard) to disk as "Attachment.pdf", so MM_FILES carries no real name. The raw
# message on stdin still holds it, inside the encrypted body:
# - PGP/MIME is decrypted with gpg, if installed.
# - S/MIME (encrypted or opaque-signed) is decoded with macOS' own
#   `security cms`, which uses the S/MIME identities in the Keychain.
module MimeNames
  GPG_CANDIDATES = %w[
    /opt/homebrew/bin/gpg
    /usr/local/bin/gpg
    /usr/local/MacGPG2/bin/gpg
    /usr/bin/gpg
  ].freeze
  SECURITY = "/usr/bin/security"
  SMIME_TYPES = %w[application/pkcs7-mime application/x-pkcs7-mime].freeze

  module_function

  # Returns [{ mime: "application/pdf", filename: "Invoice.pdf" }, ...] in message order.
  def attachments(raw)
    return [] if raw.nil? || raw.empty?

    walk(raw.dup.force_encoding(Encoding::BINARY))
  rescue StandardError
    []
  end

  def walk(entity, depth = 0)
    return [] if depth > 10

    headers, body = split_entity(entity)
    type, type_params = parse_header(headers["content-type"] || "text/plain")

    if type == "multipart/encrypted"
      decrypted = decrypt(body)
      return decrypted ? walk(decrypted, depth + 1) : []
    end

    if SMIME_TYPES.include?(type) && type_params["smime-type"].to_s.downcase != "certs-only"
      der = headers["content-transfer-encoding"].to_s.match?(/base64/i) ? body.unpack1("m") : body
      decoded = cms_decode(der)
      return decoded ? walk(decoded, depth + 1) : []
    end

    if type.start_with?("multipart/")
      boundary = type_params["boundary"]
      return [] unless boundary

      return split_multipart(body, boundary).flat_map { |part| walk(part, depth + 1) }
    end

    disposition, disposition_params = parse_header(headers["content-disposition"] || "")
    filename = disposition_params["filename"] || type_params["name"]
    return [] if filename.nil? && disposition != "attachment"

    [{ mime: type, filename: filename && sanitize(filename) }]
  end

  def split_entity(entity)
    head, body = entity.split(/\r?\n\r?\n/, 2)
    headers = {}
    head.to_s.gsub(/\r?\n[ \t]+/, " ").each_line do |line|
      name, value = line.split(":", 2)
      next unless value

      headers[name.strip.downcase] ||= value.strip
    end
    [headers, body.to_s]
  end

  def split_multipart(body, boundary)
    delimiter = /^--#{Regexp.escape(boundary)}(--)?[ \t]*\r?$\n?/
    segments = body.split(delimiter, -1)
    # segments[0] is the preamble; captured "--" markers appear as separate entries.
    parts = []
    closed = false
    segments.drop(1).each do |segment|
      if segment == "--"
        closed = true
        next
      end
      break if closed
      next if segment.nil?

      parts << segment
    end
    parts
  end

  # Parses `value; key=val; key*=charset''pct; key*0*=...` into [value, params].
  def parse_header(header)
    value, rest = header.split(";", 2)
    params = {}
    continuations = Hash.new { |h, k| h[k] = {} }

    rest.to_s.scan(/\s*([^=\s;]+)\s*=\s*("(?:[^"\\]|\\.)*"|[^;]*)/) do |key, raw_value|
      key = key.downcase
      raw_value = raw_value.strip
      raw_value = raw_value[1..-2].gsub(/\\(.)/, '\1') if raw_value.start_with?('"')

      if (m = key.match(/\A(.+?)\*(\d+)(\*)?\z/))
        continuations[m[1]][m[2].to_i] = [raw_value, !m[3].nil?]
      elsif key.end_with?("*")
        params[key.chomp("*")] = decode_rfc2231(raw_value)
      else
        params[key] ||= decode_rfc2047(raw_value)
      end
    end

    continuations.each do |key, pieces|
      ordered = pieces.sort.map(&:last)
      encoded = ordered.first&.last
      joined = ordered.map(&:first).join
      params[key] = encoded ? decode_rfc2231(joined) : decode_rfc2047(joined)
    end

    [value.to_s.strip.downcase, params]
  end

  def decode_rfc2231(value)
    charset, _lang, text = value.split("'", 3)
    if text.nil?
      text = value
      charset = "UTF-8"
    end
    to_utf8(CGI.unescape(text.gsub("+", "%2B")), charset)
  end

  def decode_rfc2047(value)
    decoded = value.gsub(/=\?([^?]+)\?([BbQq])\?([^?]*)\?=(?:\s+(?==\?))?/) do
      charset = Regexp.last_match(1)
      encoding = Regexp.last_match(2).upcase
      text = Regexp.last_match(3)
      bytes = if encoding == "B"
                text.unpack1("m")
              else
                text.tr("_", " ").gsub(/=([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }
              end
      to_utf8(bytes, charset)
    end
    to_utf8(decoded, "UTF-8")
  end

  def to_utf8(bytes, charset)
    bytes.dup.force_encoding(charset.sub(/\*.*/, "")).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
  rescue ArgumentError, EncodingError
    bytes.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def sanitize(filename)
    File.basename(filename.tr("/:", "--")).strip
  end

  def decrypt(body)
    armored = body[/-----BEGIN PGP MESSAGE-----.*?-----END PGP MESSAGE-----/m]
    gpg = GPG_CANDIDATES.find { |path| File.executable?(path) }
    return nil unless armored && gpg

    out, _err, status = Open3.capture3(gpg, "--batch", "--quiet", "--decrypt", stdin_data: armored, binmode: true)
    status.success? ? out : nil
  rescue StandardError
    nil
  end

  # Decodes S/MIME enveloped (encrypted) or opaque-signed data. Decryption uses
  # the matching identity from the Keychain; returns nil when none is available.
  def cms_decode(der)
    return nil if der.nil? || der.empty? || !File.executable?(SECURITY)

    out, _err, status = Open3.capture3(SECURITY, "cms", "-D", stdin_data: der, binmode: true)
    status.success? && !out.empty? ? out : nil
  rescue StandardError
    nil
  end
end
