#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>

#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

void WriteSeed(const std::filesystem::path& directory, const std::string& name,
               const std::string& extension, const cv::Mat& image, bool required)
{
    if (!cv::haveImageWriter(extension))
    {
        if (required)
        {
            throw std::runtime_error("Required encoder is unavailable: " + extension);
        }
        std::cout << "unsupported " << extension << '\n';
        return;
    }

    std::vector<unsigned char> encoded;
    if (!cv::imencode(extension, image, encoded) || encoded.empty())
    {
        throw std::runtime_error("Encoder produced no seed: " + extension);
    }

    const std::filesystem::path path = directory / (name + extension);
    std::ofstream output(path, std::ios::binary);
    output.write(reinterpret_cast<const char*>(encoded.data()), static_cast<std::streamsize>(encoded.size()));
    if (!output)
    {
        throw std::runtime_error("Could not write seed: " + path.string());
    }
    std::cout << "seed " << path.filename().string() << ' ' << encoded.size() << '\n';
}

cv::Mat MakeColorImage(int dimension = 8)
{
    cv::Mat image(dimension, dimension, CV_8UC3);
    for (int y = 0; y < image.rows; ++y)
    {
        for (int x = 0; x < image.cols; ++x)
        {
            image.at<cv::Vec3b>(y, x) = cv::Vec3b(
                static_cast<unsigned char>(x * 17),
                static_cast<unsigned char>(y * 19),
                static_cast<unsigned char>((x + y) * 11));
        }
    }
    return image;
}

cv::Mat MakeFloatImage()
{
    cv::Mat image(8, 8, CV_32FC3);
    for (int y = 0; y < image.rows; ++y)
    {
        for (int x = 0; x < image.cols; ++x)
        {
            image.at<cv::Vec3f>(y, x) = cv::Vec3f(x / 8.0F, y / 8.0F, (x + y) / 16.0F);
        }
    }
    return image;
}

} // namespace

int main(int argc, char** argv)
{
    if (argc != 2)
    {
        std::cerr << "usage: codec_fuzz_seed_generator <output-directory>\n";
        return 2;
    }

    try
    {
        const std::filesystem::path directory = std::filesystem::absolute(argv[1]);
        std::filesystem::create_directories(directory);
        cv::setNumThreads(1);

        const cv::Mat color = MakeColorImage();
        const cv::Mat floating = MakeFloatImage();
        WriteSeed(directory, "seed", ".png", color, true);
        WriteSeed(directory, "seed", ".jpg", color, true);
        WriteSeed(directory, "seed", ".bmp", color, true);
        WriteSeed(directory, "seed", ".tiff", color, true);
        WriteSeed(directory, "seed", ".webp", color, false);
        // OpenJPEG's default six resolutions need at least 32 pixels per side.
        WriteSeed(directory, "seed", ".jp2", MakeColorImage(32), false);
        WriteSeed(directory, "seed", ".exr", floating, false);
        WriteSeed(directory, "seed", ".hdr", floating, false);
        WriteSeed(directory, "seed", ".avif", color, false);

        cv::Mat flipped;
        cv::flip(color, flipped, 1);
        const std::vector<cv::Mat> pages{color, flipped};
        const std::filesystem::path multipage = directory / "seed-multipage.tiff";
        if (!cv::imwritemulti(multipage.string(), pages))
        {
            throw std::runtime_error("Could not generate the required multipage TIFF seed.");
        }
        std::cout << "seed " << multipage.filename().string() << ' '
                  << std::filesystem::file_size(multipage) << '\n';
        return 0;
    }
    catch (const cv::Exception& error)
    {
        std::cerr << error.what() << '\n';
    }
    catch (const std::exception& error)
    {
        std::cerr << error.what() << '\n';
    }

    return 1;
}
