# frozen_string_literal: true

# Build-time check of the advent calendar data (_data/advent.yml).
#
# A broken calendar file must fail the build with a precise list of problems
# instead of quietly rendering a broken page. On a pull request that fails
# `validate / build` and `preview / preview`; `jekyll serve` prints the
# problems as "Error:" and keeps serving the last good build.
#
# Rules:
#   - only known keys, so typos such as `link:` or `size:` are caught
#   - required settings and door fields are present and of the right type
#   - the doors' days and `layout` are each exactly the days 1..24
#   - the door shapes, placed in `layout` order, fill the 6-, 4- and
#     3-column grids of assets/advent/advent.css without gaps
#   - links have a url starting with https://, http://, mailto: or /
#   - body and try are Markdown only: no raw HTML, no kramdown attribute
#     lists except {: lang="..."} (they are rendered unescaped)
#   - icon is a single emoji; preview_host is a host name
#   - `timezone` is an IANA zone (Area/Location or UTC, checked against the
#     system zone database where it has that area)
#
# Jekyll loads _plugins/ because CI and local builds run Jekyll through
# Bundler (not in GitHub Pages' safe mode).
module AdventCheck
  DOORS = 24
  # Keep in sync with the .advent-grid column counts in advent.css.
  GRID_COLUMNS = [6, 4, 3].freeze
  # [columns, rows] a door spans; every other door takes one cell.
  SPANS = { 'big' => [2, 2], 'wide' => [2, 1], 'tall' => [1, 2] }.freeze

  SETTINGS = {
    'year' => :required, 'timezone' => :required, 'recipient' => :required,
    'from' => :required, 'title' => :required, 'lead' => :required,
    'preview_host' => :optional, 'layout' => :required, 'doors' => :required
  }.freeze
  DOOR_KEYS = {
    'day' => :required, 'icon' => :required, 'category' => :required,
    'title' => :required, 'body' => :required, 'shape' => :optional,
    'title_lang' => :optional, 'links' => :optional, 'try' => :optional,
    'word' => :optional
  }.freeze
  WORD_KEYS = { 'de' => :required, 'en' => :required, 'example' => :optional }.freeze
  LINK_KEYS = { 'url' => :required, 'label' => :optional }.freeze
  TEXT_SETTINGS = %w[timezone recipient from title lead preview_host].freeze
  TEXT_DOOR_FIELDS = %w[icon category title body title_lang try].freeze
  # Likely mix-ups, e.g. the alicechonga calendar's link/linkText fields.
  HINTS = {
    'size' => 'shape', 'link' => 'links', 'linkText' => 'links', 'url' => 'links',
    'words' => 'word', 'tries' => 'try', 'lang' => 'title_lang'
  }.freeze

  URL_PATTERN = %r{\A(?:https?://\S+|mailto:\S+|/\S*)\z}
  LANG_PATTERN = /\A[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*\z/
  HOST_PATTERN = /\A[a-z0-9-]+(?:\.[a-z0-9-]+)+\z/
  # One emoji (or a short symbol sequence): no whitespace, no markup.
  ICON_PATTERN = /\A[^\s<>&"']{1,16}\z/
  # Raw HTML in Markdown: tags, end tags, comments, doctypes, processing
  # instructions. Markdown autolinks such as <https://...> stay allowed.
  RAW_HTML_PATTERN = %r{<(?!https?://|mailto:)[A-Za-z!/?]}
  # kramdown attribute lists other than {: lang="..."}, and {::extensions}.
  BAD_IAL_PATTERN = /\{:(?!\s*lang="[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*"\s*\})/
  # Area/Location (Africa/Nairobi, America/Argentina/Buenos_Aires) or UTC.
  ZONE_PATTERN = %r{\A(?:UTC|[A-Z][A-Za-z]+(?:/[A-Za-z0-9_+-]+)+)\z}
  ZONEINFO = '/usr/share/zoneinfo'

  module_function

  # Returns human-readable problems; an empty list means the data is valid.
  def problems(data)
    return ['the file must be a mapping of settings and doors'] unless data.is_a?(Hash)

    errors = []
    check_keys(errors, 'settings', data, SETTINGS)
    check_settings(errors, data)

    doors = data['doors']
    return errors unless list_of(errors, 'doors', data, doors)

    doors.each_with_index { |door, index| check_door(errors, door, index) }
    # Invalid days are already reported per door; only look for gaps and repeats.
    days = doors.filter_map { |door| door['day'] if door.is_a?(Hash) && valid_day?(door['day']) }
    doors_ok = check_days(errors, 'doors', days) && doors.all?(Hash)

    layout = data['layout']
    return errors unless list_of(errors, 'layout', data, layout)

    layout_ok = check_days(errors, 'layout', layout)
    check_grid(errors, layout, doors) if doors_ok && layout_ok
    errors
  end

  def list_of(errors, key, data, value)
    return true if value.is_a?(Array)

    errors << "#{key}: must be a list" if data.key?(key)
    false
  end

  def check_keys(errors, where, hash, spec)
    (hash.keys.map(&:to_s) - spec.keys).each do |key|
      hint = HINTS.key?(key) ? " (did you mean \"#{HINTS[key]}\"?)" : ''
      errors << "#{where}: unknown key \"#{key}\"#{hint}"
    end
    spec.each do |key, need|
      errors << "#{where}: \"#{key}\" is missing or empty" if need == :required && blank?(hash[key])
    end
  end

  def blank?(value)
    value.nil? || (value.respond_to?(:empty?) && value.empty?) ||
      (value.is_a?(String) && value.strip.empty?)
  end

  def check_settings(errors, data)
    year = data['year']
    if data.key?('year') && !(year.is_a?(Integer) && year.between?(2000, 2999))
      errors << "year: must be a year such as 2026, not #{year.inspect}"
    end
    TEXT_SETTINGS.each do |key|
      errors << "#{key}: must be text" if data.key?(key) && !data[key].is_a?(String)
    end
    zone = data['timezone']
    check_timezone(errors, zone) if zone.is_a?(String)
    host = data['preview_host']
    return unless host.is_a?(String) && !host.match?(HOST_PATTERN)

    errors << "preview_host: must be a host name such as curveball-ventures.info, not #{host.inspect}"
  end

  # The format check decides. The zone file lookup only runs where the zone's
  # area directory exists, so a host without the legacy aliases (Ubuntu's
  # tzdata-legacy) does not reject a zone that other hosts accept.
  def check_timezone(errors, zone)
    known = zone.match?(ZONE_PATTERN)
    if known && zone != 'UTC'
      area = File.join(ZONEINFO, zone.split('/').first)
      known = File.file?(File.join(ZONEINFO, zone)) if File.directory?(area)
    end
    errors << "timezone: #{zone.inspect} is not an IANA time zone such as Africa/Nairobi" unless known
  end

  def check_door(errors, door, index)
    unless door.is_a?(Hash)
      errors << "doors[#{index}]: must be a mapping with day, icon, category, title and body"
      return
    end

    day = door['day']
    where = valid_day?(day) ? "door #{day}" : "doors[#{index}]"
    check_keys(errors, where, door, DOOR_KEYS)
    if door.key?('day') && !valid_day?(day)
      errors << "#{where}: day must be a number from 1 to #{DOORS}, not #{day.inspect}"
    end
    TEXT_DOOR_FIELDS.each do |key|
      errors << "#{where}: #{key} must be text" if door.key?(key) && !door[key].is_a?(String)
    end
    shape = door['shape']
    if door.key?('shape') && !SPANS.key?(shape)
      errors << "#{where}: shape must be #{SPANS.keys.join(', ')} or left out, not #{shape.inspect}"
    end
    lang = door['title_lang']
    if lang.is_a?(String) && !lang.match?(LANG_PATTERN)
      errors << "#{where}: title_lang must be a language tag such as de or sw, not #{lang.inspect}"
    end
    icon = door['icon']
    if icon.is_a?(String) && !icon.match?(ICON_PATTERN)
      errors << "#{where}: icon must be one emoji, not #{icon.inspect}"
    end
    check_markdown(errors, where, door)
    check_word(errors, where, door['word']) if door.key?('word')
    check_links(errors, where, door['links']) if door.key?('links')
  end

  # body and try are rendered unescaped (markdownify). Allow Markdown only:
  # no raw HTML, and no kramdown attribute list except {: lang="..."}.
  def check_markdown(errors, where, door)
    %w[body try].each do |key|
      text = door[key]
      next unless text.is_a?(String)

      errors << "#{where}: #{key} must not contain raw HTML; use Markdown" if text.match?(RAW_HTML_PATTERN)
      errors << "#{where}: #{key} may only use the attribute list {: lang=\"…\"}" if text.match?(BAD_IAL_PATTERN)
    end
  end

  def check_word(errors, where, word)
    unless word.is_a?(Hash)
      errors << "#{where}: word must be a mapping with de, en and an optional example"
      return
    end

    check_keys(errors, "#{where} word", word, WORD_KEYS)
    WORD_KEYS.each_key do |key|
      errors << "#{where} word: #{key} must be text" if word.key?(key) && !word[key].is_a?(String)
    end
  end

  def check_links(errors, where, links)
    unless links.is_a?(Array) && !links.empty?
      errors << "#{where}: links must be a list of entries with url and label"
      return
    end

    links.each_with_index do |link, index|
      at = "#{where} links[#{index}]"
      unless link.is_a?(Hash)
        errors << "#{at}: must be a mapping with url and label"
        next
      end
      check_keys(errors, at, link, LINK_KEYS)
      url = link['url']
      if !url.nil? && !(url.is_a?(String) && url.strip.match?(URL_PATTERN))
        errors << "#{at}: url #{url.inspect} must start with https://, http://, mailto: or /"
      end
      errors << "#{at}: label must be text" if link.key?('label') && !link['label'].is_a?(String)
    end
  end

  def valid_day?(day)
    day.is_a?(Integer) && day.between?(1, DOORS)
  end

  # Reports duplicates, gaps and foreign values; true when `days` is exactly 1..24.
  def check_days(errors, what, days)
    numbers = days.select { |day| valid_day?(day) }
    twice = numbers.tally.select { |_, count| count > 1 }.keys.sort
    missing = (1..DOORS).to_a - numbers
    foreign = days - numbers
    errors << "#{what}: day #{twice.join(', ')} listed more than once" unless twice.empty?
    errors << "#{what}: day #{missing.join(', ')} missing" unless missing.empty?
    errors << "#{what}: #{foreign.map(&:inspect).join(', ')} not a day from 1 to #{DOORS}" unless foreign.empty?
    twice.empty? && missing.empty? && foreign.empty?
  end

  def check_grid(errors, layout, doors)
    shapes = doors.grep(Hash).to_h { |door| [door['day'], door['shape']] }
    cells = layout.sum { |day| SPANS.fetch(shapes[day], [1, 1]).inject(:*) }
    GRID_COLUMNS.each do |columns|
      gaps = empty_cells(layout, shapes, columns)
      next if gaps.zero?

      errors << "layout: the #{columns}-column grid has #{gaps} empty cell(s) (#{cells} cells in total); " \
                'reorder layout or change shapes'
    end
  end

  # Simulates CSS grid auto-placement with `grid-auto-flow: row dense`: in
  # `layout` order, each door takes the first free position, scanning from the
  # top-left, where its span fits. Returns the empty cells left in the grid.
  def empty_cells(layout, shapes, columns)
    taken = {}
    layout.each do |day|
      width, height = SPANS.fetch(shapes[day], [1, 1])
      width = [width, columns].min
      row = 0
      loop do
        column = (0..(columns - width)).find do |col|
          (0...height).all? { |dr| (0...width).none? { |dc| taken[[row + dr, col + dc]] } }
        end
        if column
          (0...height).each { |dr| (0...width).each { |dc| taken[[row + dr, column + dc]] = true } }
          break
        end
        row += 1
      end
    end
    rows = (taken.keys.map(&:first).max || -1) + 1
    (rows * columns) - taken.size
  end
end

Jekyll::Hooks.register :site, :post_read do |site|
  data = site.data['advent']
  next if data.nil?

  problems = AdventCheck.problems(data)
  next if problems.empty?

  # Jekyll's logger collapses newlines, so log one line per problem.
  problems.each { |problem| Jekyll.logger.error 'Advent:', problem }
  raise Jekyll::Errors::FatalException, "_data/advent.yml has #{problems.size} problem(s), listed above."
end
