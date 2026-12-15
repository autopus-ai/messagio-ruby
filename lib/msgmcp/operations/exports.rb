# frozen_string_literal: true

require "zlib"

module Msgmcp
  # XLSX downloads: bounded, framed exactly as declared, and structurally checked. The archive
  # must be the six canonical parts in a single-disk ZIP, each CRC-checked and expanded to at
  # most 32 MiB in total, with the four fixed manifest documents byte-identical to the export
  # contract and both worksheets in the canonical inline-string frame. Cell-level reconciliation
  # of rows against the query (performed by the Java SDK) is not repeated here.
  module Exports
    R = Results
    private_constant :R
    MIME = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    COMPRESSED_LIMIT = 8 * 1024 * 1024
    EXPANDED_LIMIT = 32 * 1024 * 1024
    XML = '<?xml version="1.0" encoding="UTF-8"?>'
    SHEET_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
    RELS = "http://schemas.openxmlformats.org/package/2006/relationships"
    OFFICE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    MANIFEST = {
      "[Content_Types].xml" => "#{XML}<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">" \
        "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>" \
        "<Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" " \
        "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>" \
        "<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"#{SHEET_TYPE}\"/>" \
        "<Override PartName=\"/xl/worksheets/sheet2.xml\" ContentType=\"#{SHEET_TYPE}\"/></Types>",
      "_rels/.rels" => "#{XML}<Relationships xmlns=\"#{RELS}\"><Relationship Id=\"rId1\" " \
        "Type=\"#{OFFICE}/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>",
      "xl/workbook.xml" => "#{XML}<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" " \
        "xmlns:r=\"#{OFFICE}\"><sheets><sheet name=\"Messages\" sheetId=\"1\" r:id=\"rId1\"/>" \
        "<sheet name=\"Metadata\" sheetId=\"2\" r:id=\"rId2\"/></sheets></workbook>",
      "xl/_rels/workbook.xml.rels" => "#{XML}<Relationships xmlns=\"#{RELS}\"><Relationship Id=\"rId1\" " \
        "Type=\"#{OFFICE}/worksheet\" Target=\"worksheets/sheet1.xml\"/><Relationship Id=\"rId2\" " \
        "Type=\"#{OFFICE}/worksheet\" Target=\"worksheets/sheet2.xml\"/></Relationships>"
    }.freeze
    SHEETS = %w[xl/worksheets/sheet1.xml xl/worksheets/sheet2.xml].freeze
    SHEET_PREFIX = "#{XML}<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
    SHEET_SUFFIX = "</sheetData></worksheet>"

    module_function

    def download(transport, credential, url, filename)
      response = transport.request(url, "GET", limit: COMPRESSED_LIMIT)
      Msgmcp.fail!(HttpError.new(response.status)) unless response.status == 200
      headers = response.headers
      R.protocol!(headers["content-type"] == MIME &&
                  headers["content-disposition"] == "attachment; filename=\"#{filename}\"" &&
                  headers["cache-control"] == "no-store" && headers["x-content-type-options"] == "nosniff" &&
                  headers["content-length"] == response.body.bytesize.to_s)
      parts(response.body, filename == "wallet-ledger.xlsx", credential)
      Download.new(content: response.body, filename: filename, content_type: MIME)
    end

    # The validated parts of one workbook, or ProtocolError.
    def parts(content, wallet, credential)
      values = Zip.entries(content.b)
      R.protocol!(values.keys.sort == (MANIFEST.keys + SHEETS).sort)
      MANIFEST.each do |name, xml|
        xml = xml.sub('name="Messages"', 'name="Ledger"') if wallet && name == "xl/workbook.xml"
        R.protocol!(values[name] == xml)
      end
      SHEETS.each { |name| R.protocol!(values[name].start_with?(SHEET_PREFIX) && values[name].end_with?(SHEET_SUFFIX)) }
      R.protocol!(values[SHEETS[0]].include?('<row r="1">'))
      R.protocol!(values.values.none? { |value| value.include?(credential) })
      values
    end

    # A minimal single-disk ZIP reader over the central directory, with CRC and size checks.
    module Zip
      module_function

      def entries(bytes)
        R.protocol!(bytes.bytesize.between?(22, COMPRESSED_LIMIT))
        stop = bytes.bytesize - 22
        signature, disk, start_disk, _here, count, size, offset, comment = bytes.byteslice(stop, 22).unpack("VvvvvVVv")
        R.protocol!(signature == 0x06054b50 && disk.zero? && start_disk.zero? && comment.zero? && count == 6 &&
                    offset + size == stop)
        at = offset
        expanded = 0
        values = {}
        count.times do
          name, value, at = entry(bytes, at, offset)
          expanded += value.bytesize
          R.protocol!(!values.key?(name) && expanded <= EXPANDED_LIMIT)
          values[name] = value
        end
        R.protocol!(at == stop)
        values
      rescue Error
        raise
      rescue StandardError
        Msgmcp.fail!(ProtocolError.new)
      end

      def entry(bytes, at, directory)
        fields = bytes.byteslice(at, 46).unpack("VvvvvvvVVVvvvvvVV")
        signature, _made, _need, flags, method, _time, _date, crc, compressed, length, name_size,
          extra, comment, _disk, _internal, _external, local = fields
        R.protocol!(signature == 0x02014b50 && extra.zero? && comment.zero? && (flags & ~0x0808).zero? &&
                    [0, 8].include?(method) && length <= EXPANDED_LIMIT)
        name = bytes.byteslice(at + 46, name_size).force_encoding(Encoding::UTF_8)
        R.protocol!(name.valid_encoding?)
        local_fields = bytes.byteslice(local, 30).unpack("VvvvvvVVVvv")
        R.protocol!(local_fields[0] == 0x04034b50 && local_fields[3] == method && local_fields[10].zero?)
        start = local + 30 + local_fields[9]
        R.protocol!(bytes.byteslice(local + 30, local_fields[9]) == name.b && start + compressed <= directory)
        raw = bytes.byteslice(start, compressed)
        value = method.zero? ? raw : inflate(raw, length)
        R.protocol!(value.bytesize == length && Zlib.crc32(value) == crc)
        text = value.force_encoding(Encoding::UTF_8)
        R.protocol!(text.valid_encoding?)
        [name, text, at + 46 + name_size]
      end

      def inflate(raw, length)
        inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
        out = +"".b
        inflater.inflate(raw) do |chunk|
          out << chunk
          R.protocol!(out.bytesize <= length)
        end
        R.protocol!(inflater.finished?)
        out
      ensure
        inflater&.close
      end
    end
  end
end
