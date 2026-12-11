#include <opencv2/imgcodecs.hpp>

#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <vector>

namespace {

constexpr std::size_t kMaximumInputBytes = 1024 * 1024;
constexpr int kMaximumDimension = 64;
constexpr std::size_t kMaximumPixels = 4096;
constexpr std::size_t kMaximumPages = 4;

void CheckDecodedImage(const cv::Mat& image)
{
    if (image.empty())
    {
        return;
    }

    if (image.dims != 2 || image.rows < 1 || image.cols < 1 ||
        image.rows > kMaximumDimension || image.cols > kMaximumDimension ||
        image.total() > kMaximumPixels)
    {
        std::abort();
    }
}

} // namespace

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size)
{
    static const bool configured = [] {
        cv::setNumThreads(1);
        return true;
    }();
    (void)configured;

    if (size == 0 || size > kMaximumInputBytes)
    {
        return 0;
    }

    std::vector<std::uint8_t> input(data, data + size);
    const cv::Mat encoded(1, static_cast<int>(size), CV_8UC1, input.data());
    try
    {
        CheckDecodedImage(cv::imdecode(encoded, cv::IMREAD_UNCHANGED));

        std::vector<cv::Mat> pages;
        cv::imdecodemulti(encoded, cv::IMREAD_UNCHANGED, pages, cv::Range(0, static_cast<int>(kMaximumPages)));
        if (pages.size() > kMaximumPages)
        {
            std::abort();
        }
        for (const cv::Mat& page : pages)
        {
            CheckDecodedImage(page);
        }
    }
    catch (const cv::Exception&)
    {
        // Malformed or unsupported image inputs are expected to fail closed.
    }

    return 0;
}
