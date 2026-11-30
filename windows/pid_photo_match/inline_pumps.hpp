#pragma once
#include <opencv2/core.hpp>
#include <string>
// Find the opposed-port pump glyph with a circular housing and one chevron.
std::string ReadInlinePumps(const cv::Mat &gray);
