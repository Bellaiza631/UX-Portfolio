#!/usr/bin/ruby -Eutf-8:utf-8
# frozen_string_literal: true
#
# Locks the confidential case studies with a password.
#
#   ruby tools/lock-pages.rb
#
# How it works
#   * Readable source pages live in _private/ (never published; see .gitignore).
#   * For each _private/*.html page, images that live under _private/ are
#     embedded into the page, then the whole page is encrypted with
#     AES-256-CBC + HMAC-SHA256, using keys derived from your password
#     (PBKDF2-SHA256, 600,000 rounds).
#   * The result is written to the site root under the same file name. It
#     contains only the lock screen and unreadable encrypted data: no
#     password, no readable text, no private image files.
#
# Run it again every time you edit a page in _private/ or change the password.
# All pages must be locked with the same password (one unlock opens them all
# for the rest of the visitor's browser session).

require "openssl"
require "base64"
require "io/console"

ROOT       = File.expand_path("..", __dir__)
PRIVATE    = File.join(ROOT, "_private")
SALT_FILE  = File.join(__dir__, "site-salt.txt")
ITERATIONS = 600_000
MIN_LENGTH = 12
MIME = {
  ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg",
  ".gif" => "image/gif", ".svg" => "image/svg+xml", ".webp" => "image/webp"
}.freeze

def read_password
  env = ENV["PORTFOLIO_PASSWORD"]
  return env if env && !env.empty?

  abort "Run this in a terminal so it can ask for the password." unless $stdin.tty?
  print "New case-study password: "
  first = $stdin.noecho(&:gets).to_s.chomp
  puts
  print "Type it again: "
  second = $stdin.noecho(&:gets).to_s.chomp
  puts
  abort "The two passwords don't match. Nothing was changed." unless first == second
  first
end

def site_salt
  unless File.exist?(SALT_FILE)
    File.write(SALT_FILE, Base64.strict_encode64(OpenSSL::Random.random_bytes(16)) + "\n")
  end
  Base64.strict_decode64(File.read(SALT_FILE).strip)
end

# Embed images stored under _private/ as data URIs. Public images (and
# placeholders whose file doesn't exist yet) keep their normal paths.
def embed_private_images(html)
  count = 0
  out = html.gsub(/(src=")([^"]+)(")/) do
    pre, path, post = Regexp.last_match(1), Regexp.last_match(2), Regexp.last_match(3)
    file = File.join(PRIVATE, path)
    mime = MIME[File.extname(path).downcase]
    if path !~ %r{\A(?:[a-z]+:|//|/)}i && mime && File.file?(file) && File.expand_path(file).start_with?(PRIVATE + "/")
      count += 1
      "#{pre}data:#{mime};base64,#{Base64.strict_encode64(File.binread(file))}#{post}"
    else
      "#{pre}#{path}#{post}"
    end
  end
  [out, count]
end

# AES-256-CBC, then HMAC-SHA256 over iv + ciphertext (encrypt-then-MAC).
# (The Mac's built-in Ruby can't do AES-GCM, so this standard pairing is used.)
def encrypt(enc_key, mac_key, plaintext)
  cipher = OpenSSL::Cipher.new("aes-256-cbc").encrypt
  cipher.key = enc_key
  iv = OpenSSL::Random.random_bytes(16)
  cipher.iv = iv
  data = cipher.update(plaintext.b) + cipher.final
  tag = OpenSSL::HMAC.digest("sha256", mac_key, iv + data)
  [iv, data, tag]
end

def escape_html(text)
  text.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub('"', "&quot;")
end

pages = Dir.glob(File.join(PRIVATE, "*.html")).sort
abort "No pages found in _private/." if pages.empty?

password = read_password
abort "Use at least #{MIN_LENGTH} characters. Nothing was changed." if password.length < MIN_LENGTH

salt = site_salt
keys = OpenSSL::PKCS5.pbkdf2_hmac(password, salt, ITERATIONS, 64, "sha256")
enc_key = keys[0, 32]
mac_key = keys[32, 32]
template = File.read(File.join(__dir__, "lock-template.html"), encoding: "utf-8")

pages.each do |src|
  html = File.read(src, encoding: "utf-8")
  title = html[%r{<title>(.*?)</title>}m, 1].to_s.strip
  title = "Protected Work | Izabella Timmons" if title.empty?
  html, embedded = embed_private_images(html)
  iv, data, tag = encrypt(enc_key, mac_key, html)

  page = template
         .sub("{{TITLE}}") { escape_html(title) }
         .sub("{{SALT}}") { Base64.strict_encode64(salt) }
         .sub("{{ITERATIONS}}") { ITERATIONS.to_s }
         .sub("{{IV}}") { Base64.strict_encode64(iv) }
         .sub("{{TAG}}") { Base64.strict_encode64(tag) }
         .sub("{{DATA}}") { Base64.strict_encode64(data) }

  out = File.join(ROOT, File.basename(src))
  File.write(out, page)
  puts format("Locked %-24s %3d image(s) embedded, %5.1f MB", File.basename(src), embedded, File.size(out) / 1_048_576.0)
end
puts "Done. Open a locked page in your browser to check the password works."
