#!/usr/bin/env ruby

require "json"
require "open-uri"
require "set"
require "time"
require "webrick"
require "cgi"

ROOT = File.expand_path(__dir__)
PORT = Integer(ARGV[0] || ENV.fetch("PORT", "4173"))
BIND_ADDRESS = ENV.fetch("BIND_ADDRESS", "0.0.0.0")
ROOT_ENTRYPOINT_CANDIDATES = ["index.html", "live-values.html", "sailor-piece-live-value-table-discord.html"].freeze
SAILOR_PIECE_GAME_ID = "b97b498b-4ebc-49e9-a1da-d275d43edd53"
TRADE_ADS_SOURCE_URL = ENV.fetch("TRADE_ADS_SOURCE_URL", "https://sailor-piece.vaultedvaluesx.com/api/trade-ads")
VALUE_LIST_SOURCE_URL = ENV.fetch("VALUE_LIST_SOURCE_URL", "https://sailor-piece.vaultedvaluesx.com/value-list")
BEEBOM_SAILOR_PIECE_SEARCH_URL = ENV.fetch("BEEBOM_SAILOR_PIECE_SEARCH_URL", "https://beebom.com/?s=sailor+piece")
VALUE_LIST_CACHE_SECONDS = 60
TRADE_AVERAGE_WINDOW_HOURS = 12
TRADE_AVERAGE_CACHE_SECONDS = 300
TRADE_ADS_MAX_PAGES = 25
BEEBOM_GUIDES_CACHE_SECONDS = 600
BEEBOM_ARTICLE_CACHE_SECONDS = 600
BEEBOM_SEARCH_MAX_PAGES = 15

def concrete_trade_items(entries)
  Array(entries).each_with_object([]) do |entry, items|
    item_name = entry["item"].to_s.strip
    quantity = entry["amount"].to_f
    next if item_name.empty? || item_name.start_with?("trade-option:")
    next unless quantity.positive?

    items << {
      "item" => item_name,
      "amount" => quantity
    }
  end
end

OFFER_SIDE_ONLY_CATEGORIES = ["Game Pass"].freeze
UPPER_PERCENTILE_VALUE_TITLES = ["2x Drop", "2x Luck", "Madoka Set", "Ragna Set"].freeze
CRR_RANGE_REGEX = /
  (?<first>\d[\d,.]*)
  \s*(?<first_suffix>[kmb]?)
  \s*(?:-|to)\s*
  (?<second>\d[\d,.]*)
  \s*(?<second_suffix>[kmb]?)
  \s*(?:de\s+|pure\s+)?crr(?:s)?\b
/ix
CRR_SINGLE_REGEX = /
  (?<value>\d[\d,.]*)
  \s*(?<suffix>[kmb]?)
  \s*(?:de\s+|pure\s+)?crr(?:s)?\b
/ix
CRR_POSTFIX_REGEX = /
  \bcrr(?:s)?\b
  [^\d]{0,12}
  (?<value>\d[\d,.]*)
  \s*(?<suffix>[kmb]?)
/ix
TOTAL_CRR_REGEX = /
  (?:
    total(?:ling|s)? |
    in\s+total |
    altogether
  )
  [^\d]{0,12}
  (?<value>\d[\d,.]*)
  \s*(?<suffix>[kmb]?)
  \s*(?:de\s+|pure\s+)?crr(?:s)?\b
/ix
PER_UNIT_CRR_REGEX = /
  (?<value>\d[\d,.]*)
  \s*(?<suffix>[kmb]?)
  \s*(?:de\s+|pure\s+)?crr(?:s)?\b
  [^\w]{0,10}
  (?:
    each |
    per\b |
    for\s+each |
    for\s+every |
    \/ 
  )
/ix
PER_UNIT_PREFIX_CRR_REGEX = /
  (?:
    each |
    per\b |
    for\s+each |
    for\s+every
  )
  [^\d]{0,24}
  (?<value>\d[\d,.]*)
  \s*(?<suffix>[kmb]?)
  \s*(?:de\s+|pure\s+)?crr(?:s)?\b
/ix
VALUE_LIST_ITEM_PATTERN = /
  \\\"id\\\":\\\"(?<id>[^\\]+)\\\",
  \\\"slug\\\":\\\"(?<slug>[^\\]+)\\\",
  \\\"name\\\":\\\"(?<name>(?:\\\\.|[^\\])*)\\\",
  \\\"category\\\":\\\"(?<category>(?:\\\\.|[^\\])*)\\\",
  \\\"imageUrl\\\":\\\"(?<image>(?:\\\\.|[^\\])*)\\\",
  \\\"secondaryImageUrl\\\":(?:\\\"(?:\\\\.|[^\\])*\\\"|\$undefined),
  \\\"displayFields\\\":\[(?<display_fields>.*?)\],
  \\\"overflowFields\\\":
/mx
VALUE_LIST_FIELD_PATTERN = /
  \\\"id\\\":\\\"(?<id>[^\\]+)\\\",
  \\\"label\\\":\\\"(?<label>(?:\\\\.|[^\\])*)\\\",
  \\\"value\\\":(?<value>\\\"(?:\\\\.|[^\\])*\\\"|-?\d+(?:\.\d+)?),
  \\\"isOverflow\\\":(?:true|false)
/mx
BEEBOM_CONTENT_START_MARKER = '<div class="beebom-single-content entry-content highlight">'.freeze
BEEBOM_CONTENT_END_MARKER = '<div class="beebom-single-content-author">'.freeze
BEEBOM_PARAGRAPH_PATTERN = /<p[^>]*>(?<text>.*?)<\/p>/mx
BEEBOM_LIST_ITEM_PATTERN = /<li[^>]*>(?<text>.*?)<\/li>/mx
BEEBOM_HEADING_PATTERN = /<h(?<level>[23])[^>]*>(?<heading>.*?)<\/h[23]>/mx
BEEBOM_FAQ_PATTERN = /
  <strong\s+class="schema-faq-question">(?<question>.*?)<\/strong>\s*
  <p\s+class="schema-faq-answer">(?<answer>.*?)<\/p>
/mx

def canonical_item_name(value)
  value.to_s.tr("’", "'").downcase.gsub(/\s+/, " ").strip
end

def parse_number_token(number_text, suffix_text = "")
  raw_text = number_text.to_s.strip.downcase.gsub(/\s+/, "")
  return nil if raw_text.empty?

  normalized_text =
    if raw_text.include?(".") && raw_text.include?(",")
      raw_text.delete(",")
    elsif raw_text.count(",") == 1 && !raw_text.include?(".") && raw_text.split(",").last.length != 3
      raw_text.tr(",", ".")
    else
      raw_text.delete(",")
    end

  numeric = Float(normalized_text)
  multiplier = case suffix_text.to_s.downcase
               when "k" then 1_000
               when "m" then 1_000_000
               when "b" then 1_000_000_000
               else 1
               end

  numeric * multiplier
rescue ArgumentError, TypeError
  nil
end

def parse_crr_amount_from_text(text)
  text = text.to_s
  return nil if text.empty?

  if (total_match = text.match(TOTAL_CRR_REGEX))
    value = parse_number_token(total_match[:value], total_match[:suffix])
    return value if value&.positive?
  end

  if (range_match = text.match(CRR_RANGE_REGEX))
    values = [
      parse_number_token(range_match[:first], range_match[:first_suffix]),
      parse_number_token(range_match[:second], range_match[:second_suffix])
    ].compact
    return values.sum / values.length if values.any?
  end

  if (single_match = text.match(CRR_SINGLE_REGEX))
    value = parse_number_token(single_match[:value], single_match[:suffix])
    return value if value&.positive?
  end

  if (postfix_match = text.match(CRR_POSTFIX_REGEX))
    value = parse_number_token(postfix_match[:value], postfix_match[:suffix])
    return value if value&.positive?
  end

  nil
end

def parse_per_unit_crr_amount(text)
  content = text.to_s
  return nil if content.empty?

  if (match = content.match(PER_UNIT_CRR_REGEX))
    value = parse_number_token(match[:value], match[:suffix])
    return value if value&.positive?
  end

  if (match = content.match(PER_UNIT_PREFIX_CRR_REGEX))
    value = parse_number_token(match[:value], match[:suffix])
    return value if value&.positive?
  end

  nil
end

def extract_crr_amount(ad, quantity_hint = nil)
  additional_amounts = [
    parse_number_token(ad["offerAdditionalAmount"]),
    parse_number_token(ad["requestAdditionalAmount"])
  ].compact.select(&:positive?)
  return additional_amounts.max if additional_amounts.any?

  text_candidates = [
    ad["title"],
    ad["description"],
    ad.dig("raw", "title"),
    ad.dig("raw", "description")
  ].compact.map(&:to_s).reject(&:empty?)

  text_candidates.each do |text|
    total_amount = parse_crr_amount_from_text(text)
    return total_amount if total_amount&.positive?
  end

  if quantity_hint.to_f > 1
    text_candidates.each do |text|
      per_unit_amount = parse_per_unit_crr_amount(text)
      return per_unit_amount * quantity_hint.to_f if per_unit_amount&.positive?
    end
  end

  nil
end

def decode_json_fragment(value)
  JSON.parse(%("#{value}"))
rescue JSON::ParserError
  value
end

def parse_value_list_field_value(raw_value)
  if raw_value.start_with?("\\\"")
    decode_json_fragment(raw_value[2...-2])
  elsif raw_value.include?(".")
    raw_value.to_f
  else
    raw_value.to_i
  end
end

def parse_value_list_html_items(html)
  html.to_s.scan(VALUE_LIST_ITEM_PATTERN).map do |id, slug, name, category, image, display_fields|
    field_values = {}

    display_fields.scan(VALUE_LIST_FIELD_PATTERN) do |field_id, _label, raw_value|
      field_values[field_id] = parse_value_list_field_value(raw_value)
    end

    {
      "_id" => id,
      "slug" => slug,
      "title" => decode_json_fragment(name),
      "category" => decode_json_fragment(category),
      "imageLink" => decode_json_fragment(image),
      "value" => field_values["value"],
      "value2" => field_values["value2"],
      "demand" => field_values["demand"],
      "stability" => field_values["stability"],
      "availability" => field_values["availability"]
    }
  end
end

def clean_html_text(value)
  text = value.to_s.dup
  text.gsub!(%r{<br\s*/?>}i, "\n")
  text.gsub!(%r{</p>}i, "\n")
  text.gsub!(%r{</li>}i, "\n")
  text.gsub!(%r{<[^>]+>}, " ")
  CGI.unescapeHTML(text).gsub(/\s+/, " ").strip
end

def extract_meta_content(html, attribute_name, attribute_value)
  escaped_value = Regexp.escape(attribute_value)

  patterns = [
    /<meta[^>]*#{attribute_name}=["']#{escaped_value}["'][^>]*content=["'](?<content>[^"']+)["'][^>]*>/i,
    /<meta[^>]*content=["'](?<content>[^"']+)["'][^>]*#{attribute_name}=["']#{escaped_value}["'][^>]*>/i
  ]

  patterns.each do |pattern|
    if (match = html.match(pattern))
      return CGI.unescapeHTML(match[:content]).strip
    end
  end

  nil
end

def extract_canonical_url(html)
  if (match = html.match(/<link[^>]*rel=["']canonical["'][^>]*href=["'](?<href>[^"']+)["'][^>]*>/i))
    return CGI.unescapeHTML(match[:href]).strip
  end

  nil
end

def sailor_piece_article?(title, url)
  haystack = [title, url].compact.join(" ").downcase
  haystack.include?("sailor piece") || haystack.include?("sailor-piece")
end

def normalize_beebom_title(value)
  value.to_s.downcase.gsub(/[^a-z0-9]+/, " ").strip
end

def beebom_slug_from_url(url)
  URI(url).path.split("/").reject(&:empty?).last
rescue URI::InvalidURIError
  nil
end

def build_beebom_search_page_url(page)
  return BEEBOM_SAILOR_PIECE_SEARCH_URL if page <= 1

  uri = URI(BEEBOM_SAILOR_PIECE_SEARCH_URL)
  params = URI.decode_www_form(uri.query.to_s).reject { |key, _value| key == "paged" }
  params << ["paged", page.to_s]
  uri.query = URI.encode_www_form(params)
  uri.to_s
end

def parse_beebom_search_results(html)
  html.to_s.scan(/<article id="article-card-post-\d+".*?<\/article>/m).map do |block|
    url = CGI.unescapeHTML(block[/<a href="(https:\/\/beebom\.com\/[^"]+)" rel="bookmark"/, 1].to_s.strip)
    title =
      CGI.unescapeHTML(
        block[/<a class="u-url" href="https:\/\/beebom\.com\/[^"]+" rel="bookmark" title="([^"]+)">/, 1].to_s.strip
      )
    title = CGI.unescapeHTML(block[/aria-label="([^"]+)"/, 1].to_s.strip) if title.empty?
    published_at = block[/<time class="entry-date[^"]*" datetime="([^"]+)"/, 1].to_s.strip

    next unless sailor_piece_article?(title, url)
    next if url.empty? || title.empty? || published_at.empty?

    {
      "id" => block[/article-card-post-(\d+)/, 1],
      "slug" => beebom_slug_from_url(url),
      "title" => title,
      "url" => url,
      "published_at" => published_at
    }
  end.compact
end

def beebom_search_result_card_count(html)
  html.to_s.scan(/<article id="article-card-post-\d+"/).length
end

def deduplicate_beebom_articles(articles)
  deduped = {}

  articles.each do |article|
    key = normalize_beebom_title(article["title"])
    existing = deduped[key]
    article_time = Time.parse(article["published_at"].to_s) rescue Time.at(0)
    existing_time = Time.parse(existing["published_at"].to_s) rescue Time.at(0)

    deduped[key] = article if existing.nil? || article_time >= existing_time
  end

  deduped.values.sort_by do |article|
    Time.parse(article["published_at"].to_s) rescue Time.at(0)
  end.reverse
end

def fetch_beebom_guides_feed
  articles = []

  1.upto(BEEBOM_SEARCH_MAX_PAGES) do |page|
    html = URI.open(build_beebom_search_page_url(page), &:read)
    page_articles = parse_beebom_search_results(html)
    raw_result_count = beebom_search_result_card_count(html)
    break if raw_result_count.zero?

    articles.concat(page_articles)
    break if raw_result_count < 10
  end

  deduped_articles = deduplicate_beebom_articles(articles)

  {
    "generated_at" => Time.now.utc.iso8601,
    "source_url" => BEEBOM_SAILOR_PIECE_SEARCH_URL,
    "article_count" => deduped_articles.length,
    "articles" => deduped_articles
  }
end

def extract_beebom_content_html(html)
  source = html.to_s
  start_index = source.index(BEEBOM_CONTENT_START_MARKER)
  return "" unless start_index

  start_index += BEEBOM_CONTENT_START_MARKER.length
  end_index = source.index(BEEBOM_CONTENT_END_MARKER, start_index) || source.length
  source[start_index...end_index].to_s
end

def extract_beebom_sections(html)
  content = extract_beebom_content_html(html)
  return [] if content.empty?

  heading_matches = content.to_enum(:scan, BEEBOM_HEADING_PATTERN).map do
    match = Regexp.last_match
    {
      level: match[:level].to_i,
      heading: clean_html_text(match[:heading]),
      block_start: match.begin(0),
      body_start: match.end(0),
      body_end: nil
    }
  end

  if heading_matches.empty?
    paragraphs = content.to_enum(:scan, BEEBOM_PARAGRAPH_PATTERN).map { clean_html_text(Regexp.last_match[:text]) }.reject(&:empty?)
    bullets = content.to_enum(:scan, BEEBOM_LIST_ITEM_PATTERN).map { clean_html_text(Regexp.last_match[:text]) }.reject(&:empty?)

    return [] if paragraphs.empty? && bullets.empty?

    return [
      {
        "title" => "Article Overview",
        "level" => 2,
        "summary" => paragraphs.first(3).join(" "),
        "bullets" => bullets.first(8)
      }
    ]
  end

  heading_matches.each_with_index do |heading, index|
    heading[:body_end] = index == heading_matches.length - 1 ? content.length : heading_matches[index + 1][:block_start]
  end

  heading_matches.map do |heading|
    body = content[heading[:body_start]...(heading[:body_end] || content.length)].to_s
    paragraphs = body.to_enum(:scan, BEEBOM_PARAGRAPH_PATTERN).map { clean_html_text(Regexp.last_match[:text]) }.reject(&:empty?)
    bullets = body.to_enum(:scan, BEEBOM_LIST_ITEM_PATTERN).map { clean_html_text(Regexp.last_match[:text]) }.reject(&:empty?)

    {
      "title" => heading[:heading],
      "level" => heading[:level],
      "summary" => paragraphs.first(2).join(" "),
      "bullets" => bullets.first(6)
    }
  end.reject do |section|
    section["title"].empty? || (section["summary"].empty? && section["bullets"].empty?)
  end
end

def extract_beebom_faqs(html)
  html.to_s.to_enum(:scan, BEEBOM_FAQ_PATTERN).map do
    match = Regexp.last_match
    {
      "question" => clean_html_text(match[:question]),
      "answer" => clean_html_text(match[:answer])
    }
  end.reject do |faq|
    faq["question"].empty? || faq["answer"].empty?
  end
end

def fetch_beebom_article(slug)
  cleaned_slug = slug.to_s.strip.gsub(%r{\A/+|/+\z}, "")
  raise "Missing article slug." if cleaned_slug.empty?

  article_url = "https://beebom.com/#{cleaned_slug}/"
  html = URI.open(article_url, &:read)
  title = extract_meta_content(html, "property", "og:title")
  canonical_url = extract_canonical_url(html) || article_url
  raise "Article was not a Sailor Piece guide." unless sailor_piece_article?(title, canonical_url)

  {
    "slug" => cleaned_slug,
    "url" => canonical_url,
    "title" => title,
    "description" => extract_meta_content(html, "name", "description"),
    "author" => extract_meta_content(html, "name", "author") || extract_meta_content(html, "name", "parsely-author"),
    "published_at" => extract_meta_content(html, "property", "article:published_time"),
    "modified_at" => extract_meta_content(html, "property", "article:modified_time"),
    "image_url" => extract_meta_content(html, "property", "og:image"),
    "sections" => extract_beebom_sections(html),
    "faqs" => extract_beebom_faqs(html)
  }
end

def fetch_value_list_items
  html = URI.open(VALUE_LIST_SOURCE_URL, &:read)
  items = parse_value_list_html_items(html)
  raise "Value list page did not contain any parsable items." if items.empty?

  items
end

def fetch_trade_ads_page(offset = nil)
  query_parts = ["gameId=#{SAILOR_PIECE_GAME_ID}"]
  query_parts << "offset=#{offset}" if offset

  payload = JSON.parse(URI.open("#{TRADE_ADS_SOURCE_URL}?#{query_parts.join("&")}", &:read))
  ads = payload["ads"]
  raise "Trade ads payload was invalid." unless ads.is_a?(Array)

  {
    ads: ads,
    has_more: payload["hasMore"],
    next_offset: payload["nextOffset"]
  }
end

def fetch_trade_ads(cutoff: nil)
  collected_ads = []
  offset = nil
  pages_fetched = 0

  loop do
    page_payload = fetch_trade_ads_page(offset)
    page_ads = page_payload[:ads]
    break if page_ads.empty?

    collected_ads.concat(page_ads)
    pages_fetched += 1

    if cutoff
      oldest_timestamp = page_ads.each_with_object([]) do |ad, timestamps|
        timestamps << Time.parse(ad["createdAt"].to_s)
      rescue ArgumentError, TypeError
        next
      end.min

      break if oldest_timestamp && oldest_timestamp < cutoff
    end

    break unless page_payload[:has_more]
    break unless page_payload[:next_offset]
    break if pages_fetched >= TRADE_ADS_MAX_PAGES

    offset = page_payload[:next_offset]
  end

  collected_ads
end

def fetch_item_strategy_lookup(items)
  items.each_with_object({
    item_id_by_title: {},
    offer_side_only_item_ids: Set.new,
    upper_percentile_item_ids: Set.new
  }) do |item, strategy_lookup|
    item_id = item["_id"].to_s
    canonical_title = canonical_item_name(item["title"])
    next if item_id.empty? || canonical_title.empty?

    strategy_lookup[:item_id_by_title][canonical_title] = item_id
    strategy_lookup[:offer_side_only_item_ids] << item_id if OFFER_SIDE_ONLY_CATEGORIES.include?(item["category"].to_s)
    strategy_lookup[:upper_percentile_item_ids] << item_id if UPPER_PERCENTILE_VALUE_TITLES.include?(item["title"].to_s)
  end
end

def upper_percentile_value(sorted_values, percentile)
  return nil if sorted_values.empty?

  index = ((sorted_values.length - 1) * percentile).ceil
  sorted_values[index]
end

def build_trade_average_payload(value_items)
  cutoff = Time.now.utc - (TRADE_AVERAGE_WINDOW_HOURS * 60 * 60)
  ads = fetch_trade_ads(cutoff: cutoff)
  strategy_lookup = fetch_item_strategy_lookup(value_items)
  item_id_by_title = strategy_lookup[:item_id_by_title]
  offer_side_only_item_ids = strategy_lookup[:offer_side_only_item_ids]
  upper_percentile_item_ids = strategy_lookup[:upper_percentile_item_ids]
  item_prices = Hash.new { |hash, key| hash[key] = [] }

  ads.each do |ad|
    next unless ad["gameId"] == SAILOR_PIECE_GAME_ID

    created_at = Time.parse(ad["createdAt"].to_s) rescue nil
    next unless created_at && created_at >= cutoff

    offer_items = concrete_trade_items(ad["offerItems"])
    request_items = concrete_trade_items(ad["requestItems"])

    if offer_items.length == 1 && request_items.empty?
      item_id = item_id_by_title[canonical_item_name(offer_items.first["item"])]
      next unless item_id

      quantity = offer_items.first["amount"].to_f
      next unless quantity.positive?

      crr_amount = extract_crr_amount(ad, quantity)
      next unless crr_amount&.positive?

      item_prices[item_id] << (crr_amount / quantity)
      next
    end

    if request_items.length == 1 && offer_items.empty?
      item_id = item_id_by_title[canonical_item_name(request_items.first["item"])]
      next unless item_id
      next if offer_side_only_item_ids.include?(item_id)

      quantity = request_items.first["amount"].to_f
      next unless quantity.positive?

      crr_amount = extract_crr_amount(ad, quantity)
      next unless crr_amount&.positive?

      item_prices[item_id] << (crr_amount / quantity)
    end
  end

  averages = item_prices.each_with_object({}) do |(item_id, prices), hash|
    sorted = prices.compact.select { |price| price.finite? && price.positive? }.sort
    next if sorted.empty?

    computed_value = if upper_percentile_item_ids.include?(item_id)
      upper_percentile_value(sorted, 0.75)
    else
      trimmed = if sorted.length >= 5
        trim_count = [1, (sorted.length * 0.1).floor].max
        trimmed_slice = sorted[trim_count..-(trim_count + 1)]
        trimmed_slice.nil? || trimmed_slice.empty? ? sorted : trimmed_slice
      else
        sorted
      end

      trimmed.sum / trimmed.length
    end

    hash[item_id] = {
      "average_cRR" => computed_value,
      "sample_count" => sorted.length
    }
  end

  {
    "generated_at" => Time.now.utc.iso8601,
    "window_hours" => TRADE_AVERAGE_WINDOW_HOURS,
    "items" => averages
  }
end

def cached_payload(cache_entry, ttl)
  if cache_entry[:generated_at].nil? || (Time.now - cache_entry[:generated_at]) > ttl
    cache_entry[:payload] = yield
    cache_entry[:generated_at] = Time.now
  end

  cache_entry[:payload]
end

def first_available_root_entrypoint
  ROOT_ENTRYPOINT_CANDIDATES.find do |filename|
    File.file?(File.join(ROOT, filename))
  end
end

def serve_file_response(res, filename)
  path = File.join(ROOT, filename)
  return false unless File.file?(path)

  mime_type = WEBrick::HTTPUtils.mime_type(path, WEBrick::HTTPUtils::DefaultMimeTypes)
  content_type = mime_type.start_with?("text/") ? "#{mime_type}; charset=utf-8" : mime_type
  res.status = 200
  res["Content-Type"] = content_type
  res["Cache-Control"] = "no-store"
  res.body = File.binread(path)
  true
end

if $PROGRAM_NAME == __FILE__
  cache = {
    value_list: {
      generated_at: nil,
      payload: nil
    },
    trade_averages: {
      generated_at: nil,
      payload: nil
    },
    guides_feed: {
      generated_at: nil,
      payload: nil
    },
    guide_articles: {
    }
  }

  server = WEBrick::HTTPServer.new(
    Port: PORT,
    BindAddress: BIND_ADDRESS,
    DocumentRoot: ROOT,
    AccessLog: [],
    Logger: WEBrick::Log.new($stderr, WEBrick::Log::INFO)
  )

  server.mount_proc "/health" do |_req, res|
    res.status = 200
    res["Content-Type"] = "application/json; charset=utf-8"
    res["Cache-Control"] = "no-store"
    res.body = JSON.generate({ status: "ok" })
  end

  server.mount_proc "/api/value-list" do |_req, res|
    begin
      value_list = cached_payload(cache[:value_list], VALUE_LIST_CACHE_SECONDS) do
        fetch_value_list_items
      end

      res.status = 200
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate(value_list)
    rescue StandardError => error
      res.status = 500
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate({ error: error.message })
    end
  end

  server.mount_proc "/api/live-trade-averages" do |_req, res|
    begin
      value_list = cached_payload(cache[:value_list], VALUE_LIST_CACHE_SECONDS) do
        fetch_value_list_items
      end
      trade_averages = cached_payload(cache[:trade_averages], TRADE_AVERAGE_CACHE_SECONDS) do
        build_trade_average_payload(value_list)
      end

      res.status = 200
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate(trade_averages)
    rescue StandardError => error
      res.status = 500
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate({ error: error.message })
    end
  end

  server.mount_proc "/api/guides-feed" do |_req, res|
    begin
      guides_feed = cached_payload(cache[:guides_feed], BEEBOM_GUIDES_CACHE_SECONDS) do
        fetch_beebom_guides_feed
      end

      res.status = 200
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate(guides_feed)
    rescue StandardError => error
      res.status = 500
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate({ error: error.message })
    end
  end

  server.mount_proc "/api/guides-article" do |req, res|
    begin
      slug = req.query["slug"].to_s.strip
      raise "Missing article slug." if slug.empty?

      cache[:guide_articles] ||= {}
      article_cache = (cache[:guide_articles][slug] ||= { generated_at: nil, payload: nil })
      article_payload = cached_payload(article_cache, BEEBOM_ARTICLE_CACHE_SECONDS) do
        fetch_beebom_article(slug)
      end

      res.status = 200
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate(article_payload)
    rescue StandardError => error
      res.status = 500
      res["Content-Type"] = "application/json; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res["Access-Control-Allow-Origin"] = "*"
      res.body = JSON.generate({ error: error.message })
    end
  end

  server.mount_proc "/render-upload.zip" do |_req, res|
    res.status = 404
    res["Content-Type"] = "text/plain; charset=utf-8"
    res["Cache-Control"] = "no-store"
    res.body = "Not found"
  end

  server.mount_proc "/" do |req, res|
    requested_path =
      if req.path == "/"
        first_available_root_entrypoint
      else
        req.path.sub(%r{\A/}, "")
      end

    sanitized_path = requested_path.to_s

    if sanitized_path.empty? || sanitized_path.include?("..")
      res.status = 404
      res["Content-Type"] = "text/plain; charset=utf-8"
      res["Cache-Control"] = "no-store"
      res.body = "Not found"
      next
    end

    if serve_file_response(res, sanitized_path)
      next
    end

    res.status = 404
    res["Content-Type"] = "text/plain; charset=utf-8"
    res["Cache-Control"] = "no-store"
    res.body = "Not found"
  end

  trap("INT") { server.shutdown }
  trap("TERM") { server.shutdown }

  puts "Serving Purple Document Hub from #{ROOT} on http://#{BIND_ADDRESS}:#{PORT}"
  server.start
end
