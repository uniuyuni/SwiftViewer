#include <exiv2/exiv2.hpp>
#include <iostream>
#include <string>
#include <utility>

using Field = std::pair<const char*, const char*>;

int main() {
    Exiv2::XmpParser::initialize();
    const Field exifFields[] = {
        {"Make", "Exif.Image.Make"}, {"Model", "Exif.Image.Model"}, {"Orientation", "Exif.Image.Orientation"},
        {"DateTimeOriginal", "Exif.Photo.DateTimeOriginal"}, {"LensModel", "Exif.Photo.LensModel"},
        {"ISO", "Exif.Photo.ISOSpeedRatings"}, {"FNumber", "Exif.Photo.FNumber"},
        {"ExposureTime", "Exif.Photo.ExposureTime"}, {"FocalLength", "Exif.Photo.FocalLength"},
        {"MeteringMode", "Exif.Photo.MeteringMode"}, {"WhiteBalance", "Exif.Photo.WhiteBalance"},
        {"ExposureProgram", "Exif.Photo.ExposureProgram"}, {"SerialNumber", "Exif.Photo.BodySerialNumber"},
        {"GPSLatitude", "Exif.GPSInfo.GPSLatitude"}, {"GPSLongitude", "Exif.GPSInfo.GPSLongitude"},
        {"Width", "Exif.Photo.PixelXDimension"}, {"Height", "Exif.Photo.PixelYDimension"}
    };
    const Field xmpFields[] = {
        {"Rating", "Xmp.xmp.Rating"}, {"Label", "Xmp.xmp.Label"}, {"Subject", "Xmp.dc.subject"},
        {"Title", "Xmp.dc.title"}, {"Description", "Xmp.dc.description"}
    };
    auto emit = [](const char* name, std::string value) {
        for (char& ch : value)
            if (ch == '\n' || ch == '\r' || ch == '\t') ch = ' ';
        if (!value.empty()) std::cout << name << '\t' << value << '\t';
    };
    std::string path;
    while (std::getline(std::cin, path)) {
        try {
            auto image = Exiv2::ImageFactory::open(path);
            image->readMetadata();
            const auto& exif = image->exifData();
            for (auto [name, tag] : exifFields) {
                auto value = exif.findKey(Exiv2::ExifKey(tag));
                if (value != exif.end()) emit(name, value->toString());
            }
            if (exif.findKey(Exiv2::ExifKey("Exif.Photo.LensModel")) == exif.end())
                emit("LensModel", Exiv2::lensName(exif) == exif.end() ? "" : Exiv2::lensName(exif)->print(&exif));
            const auto& xmp = image->xmpData();
            for (auto [name, tag] : xmpFields) {
                auto value = xmp.findKey(Exiv2::XmpKey(tag));
                if (value != xmp.end()) emit(name, value->toString());
            }
        } catch (const Exiv2::Error&) {}
        std::cout << '\n';
    }
    Exiv2::XmpParser::terminate();
}
