import Foundation

/// Synthetic sidecars in the shapes PhotoX meets: the Mac app's, Lightroom's
/// attribute form, other prefixes and encodings, and the awkward cases the
/// editor must refuse. No real sidecar content.
enum SidecarCorpus {
    struct Sample {
        let name: String
        let text: String
        var bom = false
        var crlf = false

        var data: Data {
            var t = text
            if crlf { t = t.replacingOccurrences(of: "\n", with: "\r\n") }
            return (bom ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data(t.utf8)
        }
    }

    static let mac = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="PhotoX">
            <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" rdf:about="">
                    <xmp:Rating>4</xmp:Rating>
                    <xmp:Label>Green</xmp:Label>
                    <xmp:ModifyDate>2025-01-02T03:04:05.678Z</xmp:ModifyDate>
                    <xmp:MetadataDate>2025-01-02T03:04:05.678Z</xmp:MetadataDate>
                    <xmp:CreatorTool>PhotoX</xmp:CreatorTool>
                </rdf:Description>
            </rdf:RDF>
        </x:xmpmeta>
        """

    static let macDatesOnly = """
        <?xml version="1.0" standalone="yes"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="XMP Core 6.0.0">
            <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" rdf:about="">
                    <xmp:ModifyDate>2025-01-02T03:04:05.678Z</xmp:ModifyDate>
                    <xmp:MetadataDate>2025-01-02T03:04:05.678Z</xmp:MetadataDate>
                    <xmp:CreatorTool>PhotoX</xmp:CreatorTool>
                </rdf:Description>
            </rdf:RDF>
        </x:xmpmeta>
        """

    static let lightroom = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000 1.000000, 0000/00/00-00:00:00        ">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
            xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           xmp:Rating="3"
           xmp:Label="Red"
           xmp:MetadataDate="2025-01-02T03:04:05+01:00"
           tiff:Make="SONY"
           crs:Exposure2012="+0.35"
           crs:WhiteBalance="As Shot">
           <dc:subject>
            <rdf:Bag>
             <rdf:li>bird</rdf:li>
             <rdf:li>heron</rdf:li>
            </rdf:Bag>
           </dc:subject>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let lightroomBare = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
           tiff:Make="SONY"/>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let xapPrefix = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xap="http://ns.adobe.com/xap/1.0/"
           xap:Rating="2" xap:CreatorTool="OldTool"/>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let twoDescriptions = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:tiff="http://ns.adobe.com/tiff/1.0/" tiff:Model="ILCE-1M2"/>
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">
           <xmp:Rating>1</xmp:Rating>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let customLabel = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmp:Label="To Print" xmp:Rating="7"/>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let entityLabel = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">
           <xmp:Label>Red &amp; Blue</xmp:Label>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """

    /// Every sample the editor must handle.
    static let editable: [Sample] = [
        Sample(name: "mac", text: mac),
        Sample(name: "mac-bom-crlf", text: mac, bom: true, crlf: true),
        Sample(name: "mac-dates-only", text: macDatesOnly),
        Sample(name: "lightroom", text: lightroom),
        Sample(name: "lightroom-crlf", text: lightroom, crlf: true),
        Sample(name: "lightroom-bare", text: lightroomBare),
        Sample(name: "xap-prefix", text: xapPrefix),
        Sample(name: "two-descriptions", text: twoDescriptions),
        Sample(name: "custom-label", text: customLabel),
    ]

    // MARK: Refused

    /// exiftool writes the root with single quotes; ImageIO doesn't parse it.
    static let exiftoolSingleQuoted = """
        <?xpacket begin='\u{FEFF}' id='W5M0MpCehiHzreSzNTczkc9d'?>
        <x:xmpmeta xmlns:x='adobe:ns:meta/' x:xmptk='Image::ExifTool 13.64'>
        <rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>
         <rdf:Description rdf:about=''
          xmlns:xmp='http://ns.adobe.com/xap/1.0/'>
          <xmp:Rating>3</xmp:Rating>
         </rdf:Description>
        </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end='w'?>
        """

    static let ratingInComment = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <!-- old: <xmp:Rating>1</xmp:Rating> -->
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let defaultNamespace = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="">
           <Rating xmlns="http://ns.adobe.com/xap/1.0/">3</Rating>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let ratingWithAttributes = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">
           <xmp:Rating xml:lang="en">3</xmp:Rating>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """

    static let notXML = "this is not a sidecar"
}
