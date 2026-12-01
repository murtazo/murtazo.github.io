# frozen_string_literal: true

require "cgi"

begin
  require "liquid"
rescue LoadError
  # The standalone publication generator needs only the renderer below.
end

module BibtexPublications
  SECTION_TITLES = {
    "articles" => "Journal articles and preprints",
    "software" => "Software",
    "proceedings" => "Conference proceedings",
    "popular" => "Popular science presentations",
    "theses" => "Thesis and dissertations",
    "reports" => "Technical reports"
  }.freeze

  LINK_FIELDS = [
    ["doi", "DOI"], ["url", "URL"], ["arxiv", "arXiv"]
  ].freeze

  CANONICAL_KEY_ALIASES = {
    "Muhamadiev2020_23" => "MR4130347",
    "Muhamadiev2014_43" => "MuhamadievNazarov2014",
    "Nazarov2017_47" => "CompHistory2017",
    "Hoffman2008_54" => "hoffman2008computational"
  }.freeze

  class Parser
    def self.read(path)
      source = File.read(path, encoding: "UTF-8")
      entries = []
      offset = 0

      while (match = source.match(/@(\w+)\s*\{\s*([^,]+),/m, offset))
        type = match[1].downcase
        key = match[2].strip
        body_start = match.end(0)
        depth = 1
        cursor = body_start

        while cursor < source.length && depth.positive?
          depth += 1 if source[cursor] == "{"
          depth -= 1 if source[cursor] == "}"
          cursor += 1
        end

        body = source[body_start...(cursor - 1)]
        entry = parse_entry(type, key, body)
        entry["raw_bibtex"] = source[match.begin(0)...cursor].strip
        entries << entry
        offset = cursor
      end

      entries
    end

    def self.parse_entry(type, key, body)
      entry = { "type" => type, "key" => key }
      cursor = 0

      while cursor < body.length
        match = body.match(/([A-Za-z][\w-]*)\s*=\s*/m, cursor)
        break unless match

        field = match[1].downcase
        cursor = match.end(0)
        value, cursor = read_value(body, cursor)
        entry[field] = value.strip
        cursor += 1 while cursor < body.length && body[cursor] =~ /[\s,]/
      end

      entry
    end

    def self.read_value(body, cursor)
      if body[cursor] == "{"
        start = cursor + 1
        depth = 1
        cursor += 1
        while cursor < body.length && depth.positive?
          depth += 1 if body[cursor] == "{"
          depth -= 1 if body[cursor] == "}"
          cursor += 1
        end
        [body[start...(cursor - 1)], cursor]
      elsif body[cursor] == '"'
        start = cursor + 1
        cursor += 1
        cursor += 1 while cursor < body.length && (body[cursor] != '"' || body[cursor - 1] == "\\")
        [body[start...cursor], cursor + 1]
      else
        match = body.match(/\A([^,\n}]+)/, cursor)
        [match ? match[1] : "", match ? match.end(0) : body.length]
      end
    end
  end

  class Renderer
    def render(path, canonical_path: nil)
      entries = Parser.read(path).sort_by { |entry| entry.fetch("order", "9999").to_i }
      validate!(entries, path)
      apply_canonical_bibtex!(entries, canonical_path) if canonical_path && File.exist?(canonical_path)

      output = ["<!-- Generated from _bibliography/papers.bib using canonical records from nazarov_references.bib; do not edit by hand. -->"]
      # One numbered list per section; `start` keeps the reversed numbering
      # continuous across sections.
      remaining = SECTION_TITLES.keys.sum { |section| entries.count { |entry| entry["section"] == section } }
      SECTION_TITLES.each do |section, title|
        selected = entries.select { |entry| entry["section"] == section }
        next if selected.empty?

        output << %(<h2 class="publications-section-title">#{title}</h2>)
        output << %(<ol class="publications-list" reversed start="#{remaining}">)
        selected.each { |entry| output << render_entry(entry) }
        output << "</ol>"
        remaining -= selected.size
      end
      output << render_dialog(entries)
      output.join("\n")
    end

    private

    def apply_canonical_bibtex!(entries, canonical_path)
      canonical_entries = Parser.read(canonical_path)
      by_key = canonical_entries.to_h { |entry| [entry["key"].downcase, entry] }
      by_title = canonical_entries.group_by { |entry| normalized_title(entry["title"]) }
      by_doi = canonical_entries.reject { |entry| normalized_doi(entry["doi"]).empty? }
                                .group_by { |entry| normalized_doi(entry["doi"]) }

      entries.each do |entry|
        doi = normalized_doi(entry["doi"])
        old_bib_key = entry["bib"].to_s.split("#").last.to_s.downcase
        alias_key = CANONICAL_KEY_ALIASES[entry["key"]].to_s.downcase
        canonical = (!doi.empty? && by_doi[doi]&.first) ||
                    by_key[old_bib_key] ||
                    by_key[alias_key] ||
                    by_title[normalized_title(entry["title"])]&.first
        entry["raw_bibtex"] = canonical["raw_bibtex"] if canonical
      end
    end

    def normalized_title(value)
      value.to_s.downcase.gsub(/[^a-z0-9]+/, "")
    end

    def normalized_doi(value)
      value.to_s.downcase
           .sub(%r{https?://(dx\.)?doi\.org/}, "")
           .gsub(/[^a-z0-9.\/]+/, "")
    end

    def validate!(entries, path)
      required = %w[key author title year section order]
      errors = entries.each_with_object([]) do |entry, items|
        missing = required.select { |field| entry[field].to_s.empty? }
        items << "#{entry['key'] || '(unknown key)'}: missing #{missing.join(', ')}" unless missing.empty?
        items << "#{entry['key']}: unknown section #{entry['section']}" unless SECTION_TITLES.key?(entry["section"])
      end
      raise "Invalid publication data in #{path}:\n#{errors.join("\n")}" unless errors.empty?
    end

    def render_entry(entry)
      links = LINK_FIELDS.each_with_object([]) do |(field, label), items|
        next if entry[field].nil? || entry[field].empty?
        items << %(<a href="#{CGI.escapeHTML(entry[field])}">#{label}</a>)
      end
      if entry["pdf"] && !entry["pdf"].empty?
        links << %(<a href="#{CGI.escapeHTML(entry['pdf'])}" target="_blank" rel="noopener">PDF</a>)
      end
      template_id = "bibtex-#{entry['key'].gsub(/[^A-Za-z0-9_-]/, '-') }"
      links << %(<button type="button" class="publication-bibtex-trigger" data-bibtex-id="#{template_id}" data-bibtex-title="#{CGI.escapeHTML(entry['title'])}">BibTeX</button>)
      links_html = links.empty? ? "" : " [#{links.join('&nbsp; | ')}&nbsp;]"
      publication_venue = entry["venue"] || entry["journal"] || entry["booktitle"]
      venue = publication_venue.to_s.empty? ? "" : " <journal>#{CGI.escapeHTML(publication_venue)}</journal>"
      volume = entry["volume"].to_s.empty? ? "" : " <b>#{CGI.escapeHTML(entry['volume'])}</b>"
      details = entry["details"].to_s.empty? ? "" : " #{CGI.escapeHTML(entry['details'])}"

      <<~HTML
        <li id="#{CGI.escapeHTML(entry['key'])}">
          <p>
            <author>#{CGI.escapeHTML(entry['author'])}</author>
            #{CGI.escapeHTML(entry['title'])}.<br>
            (#{entry['year']});#{venue}#{volume}#{details}#{links_html}
          </p>
        </li>
      HTML
    end

    def render_dialog(entries)
      templates = entries.map do |entry|
        template_id = "bibtex-#{entry['key'].gsub(/[^A-Za-z0-9_-]/, '-') }"
        bibtex = entry["raw_bibtex"].lines.map(&:rstrip).join("\n")
        %(<template id="#{template_id}">{% raw %}#{CGI.escapeHTML(bibtex)}{% endraw %}</template>)
      end

      <<~HTML
        <dialog class="publication-bibtex-dialog" id="publication-bibtex-dialog" aria-labelledby="publication-bibtex-title">
          <div class="publication-bibtex-header">
            <div>
              <span class="publication-bibtex-label">BibTeX reference</span>
              <h2 id="publication-bibtex-title">BibTeX reference</h2>
            </div>
            <button type="button" class="publication-bibtex-close" aria-label="Close BibTeX window">&times;</button>
          </div>
          <pre><code id="publication-bibtex-code"></code></pre>
          <div class="publication-bibtex-actions">
            <button type="button" class="publication-bibtex-copy">Copy BibTeX</button>
            <button type="button" class="publication-bibtex-done">Close</button>
          </div>
        </dialog>
        #{templates.join("\n")}
      HTML
    end
  end

  # Builds the newest entries of the "articles" section for the Recent list
  # on the home page (written to _data/recent_papers.yml by
  # bin/generate_publications).
  class RecentRenderer
    MONTHS = %w[Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec].freeze
    SELF_NAME = /nazarov/i

    def items(path, limit: 6)
      Parser.read(path)
            .select { |entry| entry["section"] == "articles" }
            .sort_by { |entry| entry.fetch("order", "9999").to_i }
            .first(limit)
            .map { |entry| item(entry) }
    end

    private

    def item(entry)
      year = entry["year"].to_s[/\d{4}/]
      exact = entry["date"].to_s.strip[/\A\d{4}-\d{2}-\d{2}\z/]
      month = exact ? exact[5, 2].to_i : month_of(entry, year)
      {
        "date" => exact || format("%s-%02d-01", year, month || 1),
        "when" => month ? "#{MONTHS[month - 1]} #{year}" : year,
        "html" => html(entry)
      }
    end

    # Month from an optional `month` field, otherwise from the arXiv
    # identifier (YYMM.NNNNN) when it matches the entry's year.
    def month_of(entry, year)
      value = entry["month"].to_s.strip
      unless value.empty?
        return value.to_i if value.to_i.between?(1, 12)

        index = MONTHS.index { |name| value.downcase.start_with?(name.downcase) }
        return index + 1 if index
      end

      match = "#{entry['arxiv']} #{entry['details']}".match(/(\d{2})(\d{2})\.\d{4,5}/)
      return nil unless match && "20#{match[1]}" == year

      month = match[2].to_i
      month.between?(1, 12) ? month : nil
    end

    def html(entry)
      venue = (entry["journal"] || entry["venue"]).to_s
      preprint = venue.match?(/arxiv/i)
      label = preprint ? "Preprint" : "Paper"
      label += " in <i>#{CGI.escapeHTML(venue.delete('{}'))}</i>" unless preprint || venue.empty?
      coauthors = authors(entry).reject { |name| name.match?(SELF_NAME) }
      label += " with #{join_names(coauthors)}" unless coauthors.empty?

      title = CGI.escapeHTML(entry["title"].to_s.delete("{}"))
      link = link_for(entry)
      title = %(<a href="#{CGI.escapeHTML(link)}">#{title}</a>) if link
      "#{label}: #{title}."
    end

    def authors(entry)
      entry["author"].to_s.split(/\s*,\s*|\s+and\s+/)
           .map { |name| name.strip.sub(/\.+\z/, "") }
           .reject(&:empty?)
    end

    def join_names(names)
      return "#{names.first(2).join(', ')} and others" if names.size > 3
      return names.first if names.size == 1

      "#{names[0...-1].join(', ')} and #{names.last}"
    end

    def link_for(entry)
      link = %w[arxiv doi url pdf].map { |field| entry[field].to_s.strip }.find { |value| !value.empty? }
      return nil unless link

      link.start_with?("10.") ? "https://doi.org/#{link}" : link
    end
  end

  if defined?(Liquid::Tag)
    class Tag < Liquid::Tag
      def render(context)
        site = context.registers[:site]
        path = File.join(site.source, "_bibliography", "papers.bib")
        canonical_path = File.join(site.source, "_bibliography", "nazarov_references.bib")
        Renderer.new.render(path, canonical_path: canonical_path)
      end
    end

    Liquid::Template.register_tag("publications_bibliography", Tag)
  end
end
