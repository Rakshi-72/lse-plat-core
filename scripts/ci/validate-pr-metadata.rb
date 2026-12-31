#!/usr/bin/env ruby
# frozen_string_literal: true

# Validates the structured YAML change manifest inside a GitHub PR description.
# Zero external dependencies — uses Ruby stdlib (yaml, date, optparse).
#
# Usage:
#   ruby scripts/ci/validate-pr-metadata.rb --file path/to/pr-body.md [--draft]
#   PR_BODY="..." ruby scripts/ci/validate-pr-metadata.rb --env PR_BODY [--draft]

require "date"
require "optparse"
require "yaml"

START_MARKER = "<!-- lse-change-manifest:start -->"
END_MARKER   = "<!-- lse-change-manifest:end -->"

ALLOWED_TOP_KEYS = %w[
  schema_version
  change_category
  executive_summary
  work_items
  motivation
  implementation_notes
  behavioral_impact
  risk_profile
  tradeoff_justification
  verification
  runtime_config
  feature_flags
].freeze

CHANGE_CATEGORIES = %w[feature bugfix refactor chore docs infra security hotfix].freeze
RISK_LEVELS       = %w[low medium high critical].freeze
VERIFICATION_STAT = %w[pending passed waived not_applicable].freeze
COMPONENTS        = %w[platform identity catalog commerce fulfillment discovery edge app-web docs].freeze
CONFIG_ACTIONS    = %w[added modified removed none].freeze
CONFIG_SCOPES     = %w[local dev staging prod all].freeze
FLAG_TYPES        = %w[release ops experiment permission].freeze
FLAG_ACTIONS      = %w[added enabled disabled modified removed].freeze

PLACEHOLDER_RE = /\A(tbd|todo|fixme|n\/a|xxx|placeholder|none yet|\.{3,})\z/i
TEMPLATE_VAR_RE = /<[^>]{2,}>/
WORK_ITEM_RE   = /\ALSE-[1-9][0-9]*\z/
HANDLE_RE      = /\A@?[a-zA-Z0-9][a-zA-Z0-9-]*\z/
CONFIG_KEY_RE  = /\A(lse\.[a-z0-9._-]+|[A-Z][A-Z0-9_]+)\z/
FLAG_KEY_RE    = /\Alse\.[a-z0-9-]+\.[a-z0-9-]+\z/
SECRET_KEY_RE  = /(password|passwd|secret|private[_-]?key|api[_-]?key|credential|connection[_-]?string|client[_-]?secret|auth[_-]?token|access[_-]?token|refresh[_-]?token|bearer[_-]?token)/i
SECRET_VAL_RE  = /\A(ghp_|gho_|github_pat_|sk_|pk_live_|AKIA[0-9A-Z]{16}|xox[baprs]-|-----BEGIN )/i
ISO_DATE_RE    = /\A\d{4}-\d{2}-\d{2}\z/

def non_empty_string?(val)
  val.is_a?(String) && !val.strip.empty?
end

def placeholder?(val)
  s = val.strip
  return true if s.empty?
  return true if PLACEHOLDER_RE.match?(s)
  return true if TEMPLATE_VAR_RE.match?(s)

  false
end

def check_text(errors, field, val, min_len:, max_len: 2000, required: true)
  if val.nil? || (val.is_a?(String) && val.strip.empty?)
    errors << "#{field}: required non-empty string" if required
    return
  end
  unless val.is_a?(String)
    errors << "#{field}: must be a string (got #{val.class})"
    return
  end
  s = val.strip
  if placeholder?(s)
    errors << "#{field}: contains placeholder text (#{s.inspect}); replace with real details"
    return
  end
  errors << "#{field}: must be at least #{min_len} characters (got #{s.length})" if s.length < min_len
  errors << "#{field}: must be at most #{max_len} characters (got #{s.length})" if s.length > max_len
end

def check_bool(errors, field, val)
  errors << "#{field}: must be boolean true or false (got #{val.inspect})" unless val == true || val == false
end

def check_allowed_keys(errors, prefix, hash, allowed)
  unknown = hash.keys.map(&:to_s) - allowed
  errors << "#{prefix}: unknown field(s): #{unknown.join(', ')}" unless unknown.empty?
end

def extract_yaml(body)
  start_idx = body.index(START_MARKER)
  end_idx   = body.index(END_MARKER)
  if start_idx.nil? || end_idx.nil? || end_idx <= start_idx
    return [nil, "Missing #{START_MARKER} ... #{END_MARKER} block in PR description."]
  end

  block = body[(start_idx + START_MARKER.length)...end_idx]
  m = block.match(/```ya?ml\s*\r?\n(.*?)\r?\n```/m)
  return [nil, "Manifest markers found, but no fenced ```yaml ... ``` block inside them."] unless m

  [m[1], nil]
end

def parse_iso_date(val)
  str = val.is_a?(Date) ? val.strftime("%Y-%m-%d") : val.to_s.strip
  return nil unless ISO_DATE_RE.match?(str)

  Date.iso8601(str)
rescue Date::Error
  nil
end

options = { draft: false, require_qa_signoff: false }
OptionParser.new do |opts|
  opts.on("--file PATH", "Read PR body from file") { |v| options[:file] = v }
  opts.on("--env VAR", "Read PR body from environment variable") { |v| options[:env] = v }
  opts.on("--draft", "Allow verification.status: pending for draft PRs") { options[:draft] = true }
  opts.on("--require-qa-signoff", "Make verification/QA sign-off mandatory (use on deployment repo lse-plat-deploy)") { options[:require_qa_signoff] = true }
end.parse!

body =
  if options[:file]
    File.read(options[:file])
  elsif options[:env]
    ENV.fetch(options[:env], "")
  else
    warn "Specify --file PATH or --env VAR"
    exit 2
  end

raw_yaml, extract_err = extract_yaml(body)
if extract_err
  warn "::error::#{extract_err}"
  exit 1
end

begin
  data = YAML.safe_load(raw_yaml, permitted_classes: [Date], aliases: false)
rescue Psych::Exception => e
  warn "::error::Invalid YAML in PR change manifest: #{e.message}"
  exit 1
end

unless data.is_a?(Hash)
  warn "::error::PR change manifest YAML must be a mapping/object."
  exit 1
end

errors = []
warnings = []

check_allowed_keys(errors, "root", data, ALLOWED_TOP_KEYS)

# 1. schema_version (mandatory)
if data["schema_version"].to_s != "1.0" || !data["schema_version"].is_a?(String)
  errors << "schema_version: must be the quoted string \"1.0\" (got #{data['schema_version'].inspect})"
end

# 2. change_category (mandatory enum)
cat = data["change_category"]
unless cat.is_a?(String) && CHANGE_CATEGORIES.include?(cat)
  errors << "change_category: must be one of #{CHANGE_CATEGORIES.join(' | ')} (got #{cat.inspect})"
end

# 3. executive_summary (mandatory)
check_text(errors, "executive_summary", data["executive_summary"], min_len: 10, max_len: 240)

# 4. work_items (mandatory non-empty LSE-### list)
items = data["work_items"]
if !items.is_a?(Array) || items.empty?
  errors << "work_items: must be a non-empty list of Linear issue keys (e.g. [\"LSE-20\"])"
else
  items.each_with_index do |item, i|
    unless item.is_a?(String) && WORK_ITEM_RE.match?(item)
      errors << "work_items[#{i}]: must match LSE-<number> (e.g. LSE-20, got #{item.inspect})"
    end
  end
end

# 5. motivation & implementation_notes (mandatory)
check_text(errors, "motivation", data["motivation"], min_len: 15)
check_text(errors, "implementation_notes", data["implementation_notes"], min_len: 15)

# 6. behavioral_impact (mandatory object)
impact = data["behavioral_impact"]
breaking = false
if !impact.is_a?(Hash)
  errors << "behavioral_impact: must be a mapping with summary, breaking_changes, and schema_migration"
else
  check_allowed_keys(errors, "behavioral_impact", impact, %w[summary breaking_changes schema_migration affected_components])
  check_text(errors, "behavioral_impact.summary", impact["summary"], min_len: 10)
  check_bool(errors, "behavioral_impact.breaking_changes", impact["breaking_changes"])
  check_bool(errors, "behavioral_impact.schema_migration", impact["schema_migration"])
  breaking = impact["breaking_changes"] == true
  if impact.key?("affected_components") && !impact["affected_components"].nil?
    comps = impact["affected_components"]
    if !comps.is_a?(Array)
      errors << "behavioral_impact.affected_components: must be a list"
    else
      comps.each_with_index do |c, i|
        unless c.is_a?(String) && COMPONENTS.include?(c)
          errors << "behavioral_impact.affected_components[#{i}]: must be one of #{COMPONENTS.join(' | ')} (got #{c.inspect})"
        end
      end
    end
  end
end

# 7. risk_profile (mandatory object; mitigation & rollback required for medium+)
risk = data["risk_profile"]
risk_level = nil
if !risk.is_a?(Hash)
  errors << "risk_profile: must be a mapping with level (and mitigation/rollback_strategy for medium+)"
else
  check_allowed_keys(errors, "risk_profile", risk, %w[level mitigation rollback_strategy])
  risk_level = risk["level"]
  unless risk_level.is_a?(String) && RISK_LEVELS.include?(risk_level)
    errors << "risk_profile.level: must be one of #{RISK_LEVELS.join(' | ')} (got #{risk_level.inspect})"
  end
  needs_plan = %w[medium high critical].include?(risk_level)
  check_text(errors, "risk_profile.mitigation", risk["mitigation"], min_len: 10, required: needs_plan)
  check_text(errors, "risk_profile.rollback_strategy", risk["rollback_strategy"], min_len: 10, required: needs_plan)
end

# 8. verification / QA sign-off (mandatory on deployment repo via --require-qa-signoff; optional on Java/service repos)
verif = data["verification"]
verif_status = nil
if verif.nil?
  if options[:require_qa_signoff]
    errors << "verification: required mapping with status, evidence, reviewer, waiver_reason when --require-qa-signoff is enabled"
  else
    warnings << "verification omitted (optional for Java/service repos; mandatory for lse-plat-deploy)."
  end
elsif !verif.is_a?(Hash)
  errors << "verification: must be a mapping with status, evidence, reviewer, waiver_reason"
else
  check_allowed_keys(errors, "verification", verif, %w[status evidence reviewer waiver_reason])
  verif_status = verif["status"]
  unless verif_status.is_a?(String) && VERIFICATION_STAT.include?(verif_status)
    errors << "verification.status: must be one of #{VERIFICATION_STAT.join(' | ')} (got #{verif_status.inspect})"
  end

  case verif_status
  when "pending"
    if options[:draft]
      warnings << "verification.status is 'pending' (allowed while PR is draft)."
    elsif options[:require_qa_signoff]
      errors << "verification.status: 'pending' is only allowed on draft PRs when --require-qa-signoff is enabled; set passed, not_applicable, or waived"
    else
      warnings << "verification.status is 'pending' (optional for Java/service repos; mandatory for lse-plat-deploy)."
    end
  when "passed"
    check_text(errors, "verification.evidence", verif["evidence"], min_len: 10, required: true)
    reviewer = verif["reviewer"]
    unless reviewer.is_a?(String) && HANDLE_RE.match?(reviewer.strip)
      errors << "verification.reviewer: required GitHub handle (e.g. @Rakshi-72) when status is passed"
    end
  when "waived"
    check_text(errors, "verification.waiver_reason", verif["waiver_reason"], min_len: 10, required: true)
    reviewer = verif["reviewer"]
    unless reviewer.is_a?(String) && HANDLE_RE.match?(reviewer.strip)
      errors << "verification.reviewer: required GitHub handle (e.g. @Rakshi-72) when status is waived"
    end
  when "not_applicable"
    check_text(errors, "verification.evidence", verif["evidence"], min_len: 10, required: true)
  end
end

# 9. tradeoff_justification (conditional: mandatory for high/critical, breaking changes, or waived verification)
needs_justification = %w[high critical].include?(risk_level) || breaking || verif_status == "waived"
check_text(errors, "tradeoff_justification", data["tradeoff_justification"], min_len: 15, required: needs_justification)

# 10. runtime_config (optional list; never allow secret keys/values)
cfg = data.fetch("runtime_config", [])
if !cfg.nil? && !cfg.is_a?(Array)
  errors << "runtime_config: must be a list of config change entries (or [])"
elsif cfg.is_a?(Array)
  cfg.each_with_index do |entry, i|
    p = "runtime_config[#{i}]"
    unless entry.is_a?(Hash)
      errors << "#{p}: must be a mapping"
      next
    end
    check_allowed_keys(errors, p, entry, %w[key action default_value scope deploy_ref])
    key = entry["key"]
    if !key.is_a?(String) || !CONFIG_KEY_RE.match?(key)
      errors << "#{p}.key: must match lse.<dot.name> or UPPER_SNAKE_CASE (got #{key.inspect})"
    elsif SECRET_KEY_RE.match?(key)
      errors << "#{p}.key: secret-like key '#{key}' is forbidden in runtime_config; use ExternalSecret/K8s Secret refs"
    end
    action = entry["action"]
    unless action.is_a?(String) && CONFIG_ACTIONS.include?(action)
      errors << "#{p}.action: must be one of #{CONFIG_ACTIONS.join(' | ')} (got #{action.inspect})"
    end
    if entry.key?("default_value") && !entry["default_value"].nil?
      dv = entry["default_value"].to_s
      if SECRET_VAL_RE.match?(dv)
        errors << "#{p}.default_value: value looks like a secret/token and is forbidden in PR descriptions"
      end
    end
    scope = entry["scope"]
    unless scope.is_a?(String) && CONFIG_SCOPES.include?(scope)
      errors << "#{p}.scope: must be one of #{CONFIG_SCOPES.join(' | ')} (got #{scope.inspect})"
    end
    if action != "none"
      check_text(errors, "#{p}.deploy_ref", entry["deploy_ref"], min_len: 10, required: true)
      if entry["deploy_ref"].is_a?(String) && !entry["deploy_ref"].strip.start_with?("lse-plat-deploy/")
        errors << "#{p}.deploy_ref: must start with 'lse-plat-deploy/' (got #{entry['deploy_ref'].inspect})"
      end
    end
  end
end

# 11. feature_flags (optional list; enforces lifecycle & deploy path per ADR-008)
flags = data.fetch("feature_flags", [])
if !flags.nil? && !flags.is_a?(Array)
  errors << "feature_flags: must be a list of feature flag entries (or [])"
elsif flags.is_a?(Array)
  flags.each_with_index do |entry, i|
    p = "feature_flags[#{i}]"
    unless entry.is_a?(Hash)
      errors << "#{p}: must be a mapping"
      next
    end
    check_allowed_keys(errors, p, entry, %w[key type action default_state owner expires_on deploy_path])
    key = entry["key"]
    unless key.is_a?(String) && FLAG_KEY_RE.match?(key)
      errors << "#{p}.key: must match lse.<component>.<kebab-name> (got #{key.inspect})"
    end
    ftype = entry["type"]
    unless ftype.is_a?(String) && FLAG_TYPES.include?(ftype)
      errors << "#{p}.type: must be one of #{FLAG_TYPES.join(' | ')} (got #{ftype.inspect})"
    end
    action = entry["action"]
    unless action.is_a?(String) && FLAG_ACTIONS.include?(action)
      errors << "#{p}.action: must be one of #{FLAG_ACTIONS.join(' | ')} (got #{action.inspect})"
    end
    check_bool(errors, "#{p}.default_state", entry["default_state"])
    if action == "added" && ftype == "release" && entry["default_state"] == true
      warnings << "#{p}: new release flag defaults to true (ADR-008 recommends safe default false)."
    end
    owner = entry["owner"]
    unless owner.is_a?(String) && HANDLE_RE.match?(owner.strip)
      errors << "#{p}.owner: required handle (e.g. @Rakshi-72, got #{owner.inspect})"
    end
    if %w[release experiment].include?(ftype) && action != "removed"
      parsed = parse_iso_date(entry["expires_on"])
      errors << "#{p}.expires_on: required valid ISO date YYYY-MM-DD for #{ftype} flags (got #{entry['expires_on'].inspect})" if parsed.nil?
    elsif entry.key?("expires_on") && !entry["expires_on"].nil? && !entry["expires_on"].to_s.strip.empty?
      errors << "#{p}.expires_on: must be valid ISO date YYYY-MM-DD (got #{entry['expires_on'].inspect})" if parse_iso_date(entry["expires_on"]).nil?
    end
    check_text(errors, "#{p}.deploy_path", entry["deploy_path"], min_len: 10, required: true)
    if entry["deploy_path"].is_a?(String) && !entry["deploy_path"].strip.start_with?("lse-plat-deploy/")
      errors << "#{p}.deploy_path: must start with 'lse-plat-deploy/' (got #{entry['deploy_path'].inspect})"
    end
  end
end

warnings.each { |w| warn "::warning::#{w}" }

if errors.any?
  warn "PR change manifest validation FAILED (#{errors.length} error(s)):"
  errors.each { |e| warn "::error::#{e}" }
  exit 1
end

puts "PR change manifest validation PASSED (category=#{cat}, risk=#{risk_level}, work_items=#{items.join(',')}, config=#{Array(cfg).length}, flags=#{Array(flags).length})."
