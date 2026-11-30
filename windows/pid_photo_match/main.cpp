#define NOMINMAX
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <iomanip>
#include <limits>
#include "inline_pumps.hpp"
#include <opencv2/calib3d.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/imgproc.hpp>
#include <set>
#include <sstream>
#include <vector>
#include <windows.h>

namespace {
using Point = cv::Point2f;

bool ReadAll(void *dest, size_t bytes) {
  auto *p = static_cast<unsigned char *>(dest);
  while (bytes > 0) {
    DWORD n = 0;
    if (!ReadFile(GetStdHandle(STD_INPUT_HANDLE), p,
                  static_cast<DWORD>(std::min<size_t>(bytes, 65536)), &n,
                  nullptr) ||
        !n)
      return false;
    p += n;
    bytes -= n;
  }
  return true;
}

void Output(const std::string &text) {
  DWORD n;
  WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), text.data(),
            static_cast<DWORD>(text.size()), &n, nullptr);
}

struct Features {
  std::vector<cv::KeyPoint> keys;
  cv::Mat descriptors;
};

Features Describe(const cv::Mat &gray, double scale) {
  cv::Mat page;
  cv::resize(gray, page, {}, scale, scale,
             scale < 1 ? cv::INTER_AREA : cv::INTER_CUBIC);
  cv::createCLAHE(2.1, {10, 10})->apply(page, page);
  Features f;
  cv::SIFT::create(12000, 3, .012, 14)
      ->detectAndCompute(page, cv::noArray(), f.keys, f.descriptors);
  for (auto &key : f.keys)
    key.pt *= static_cast<float>(1 / scale);
  return f;
}

std::pair<int, int> Cell(const Point &p) {
  return {cvRound(p.x / 3), cvRound(p.y / 3)};
}

double HullArea(const std::vector<Point> &points) {
  if (points.size() < 3)
    return 0;
  std::vector<Point> hull;
  cv::convexHull(points, hull);
  return cv::contourArea(hull);
}

cv::Mat Band(const cv::Mat &input) {
  cv::Mat smooth, background, band;
  input.convertTo(band, CV_32F);
  cv::GaussianBlur(band, smooth, {}, .8);
  cv::GaussianBlur(smooth, background, {}, 3.0);
  cv::min(smooth - background, 55, band);
  cv::max(band, -55, band);
  return band;
}

struct Fit {
  std::vector<Point> corners;
  int matches = 0;
  double correlation = 0;
  double error = 0;
  double score() const {
    return correlation * std::sqrt(static_cast<double>(matches));
  }
};

Fit Check(const cv::Mat &query, const cv::Mat &scene, const cv::Mat &scene_band,
          const std::vector<Point> &a, const std::vector<Point> &b) {
  if (a.size() < 7)
    return {};
  cv::Mat mask;
  auto m = cv::findHomography(a, b, cv::RANSAC, 2, mask, 10000, .998);
  if (m.empty())
    return {};
  std::vector<Point> qa, sa, projected;
  cv::perspectiveTransform(a, projected, m);
  std::vector<double> errors;
  for (size_t i = 0; i < a.size(); i++) {
    if (!mask.at<uchar>(static_cast<int>(i)))
      continue;
    qa.push_back(a[i]);
    sa.push_back(b[i]);
    errors.push_back(cv::norm(b[i] - projected[i]));
  }
  if (qa.size() < 7 || qa.size() < a.size() * .065 ||
      HullArea(qa) < query.total() * .135)
    return {};
  // Refine the projection with directly observed print on an interior grid.
  // Every new point is independently tested against the surrounding pixels.
  // Repeated text can give several peaks; require a distinct best location.
  for (int pass = 0; pass < 2; pass++) {
    cv::Mat warped;
    cv::warpPerspective(query, warped, m, scene.size());
    const auto band = Band(warped);
    std::vector<Point> detail_grid, sheet_grid;
    for (int j = 1; j <= 6; j++)
      for (int i = 1; i <= 6; i++)
        detail_grid.emplace_back((query.cols - 1) * i / 7.f,
                                 (query.rows - 1) * j / 7.f);
    cv::perspectiveTransform(detail_grid, sheet_grid, m);
    std::vector<Point> observed, location;
    const int half = 9, radius = 4;
    for (size_t i = 0; i < detail_grid.size(); i++) {
      const auto v = sheet_grid[i];
      if (!std::isfinite(v.x) || !std::isfinite(v.y) ||
          std::abs(v.x) > scene.cols * 2 || std::abs(v.y) > scene.rows * 2)
        continue;
      const cv::Point center(cvRound(v.x), cvRound(v.y));
      const cv::Rect patch(center.x - half, center.y - half, 2 * half + 1,
                           2 * half + 1);
      const cv::Rect search(patch.x - radius, patch.y - radius,
                            patch.width + 2 * radius,
                            patch.height + 2 * radius);
      if ((search & cv::Rect(0, 0, scene.cols, scene.rows)) != search)
        continue;
      cv::Scalar mean, deviation;
      cv::meanStdDev(band(patch), mean, deviation);
      if (deviation[0] < 2.5)
        continue;
      cv::Mat scores;
      cv::matchTemplate(scene_band(search), band(patch), scores,
                        cv::TM_CCOEFF_NORMED);
      double high;
      cv::Point peak;
      cv::minMaxLoc(scores, nullptr, &high, nullptr, &peak);
      if (high < .40)
        continue;
      scores((cv::Rect(peak.x - 1, peak.y - 1, 3, 3) &
              cv::Rect(0, 0, scores.cols, scores.rows)))
          .setTo(-1);
      double second;
      cv::minMaxLoc(scores, nullptr, &second);
      if (high - second < .055)
        continue;
      observed.push_back(detail_grid[i]);
      location.emplace_back(v.x + peak.x - radius, v.y + peak.y - radius);
    }
    if (observed.size() < 8 || HullArea(observed) < query.total() * .15)
      break;
    // Anchor the optical refinement to the measured SIFT correspondences.
    observed.insert(observed.end(), qa.begin(), qa.end());
    location.insert(location.end(), sa.begin(), sa.end());
    const auto adjusted =
        cv::findHomography(observed, location, cv::RANSAC, 1.65);
    if (adjusted.empty())
      break;
    m = adjusted;
  }
  const float w = static_cast<float>(query.cols - 1),
              h = static_cast<float>(query.rows - 1);
  std::vector<Point> corners;
  cv::perspectiveTransform(std::vector<Point>{{0, 0}, {w, 0}, {w, h}, {0, h}},
                           corners, m);
  if (!cv::isContourConvex(corners))
    return {};
  const auto area = cv::contourArea(corners, true);
  if (area < scene.total() * .006 || area > scene.total() * 1.17 ||
      HullArea(sa) < area * .115)
    return {};
  double min_scale = 1e10, max_scale = 0;
  std::vector<cv::Point> outline;
  for (int i = 0; i < 4; i++) {
    const auto p = corners[i], delta = corners[(i + 1) % 4] - p,
               other = corners[(i + 3) % 4] - p;
    if (!std::isfinite(p.x) || !std::isfinite(p.y) || p.x < -.11 * scene.cols ||
        p.y < -.11 * scene.rows || p.x > scene.cols * 1.11 ||
        p.y > scene.rows * 1.11)
      return {};
    const double length = cv::norm(delta), orth = cv::norm(other);
    if (length < 24 || orth < 24 ||
        std::abs(delta.cross(other)) / (length * orth) < .62)
      return {};
    const double scale = length / (i % 2 ? h : w);
    min_scale = std::min(min_scale, scale);
    max_scale = std::max(max_scale, scale);
    outline.emplace_back(cvRound(p.x), cvRound(p.y));
  }
  if (max_scale > min_scale * 2.35)
    return {};
  // Test printed strokes throughout the projected photograph independently
  // of the feature points. A repeated valve or a common title cannot verify
  // a full detail. Evaluate separate quadrants to reject partial coincidences.
  cv::Mat warped, region = cv::Mat::zeros(scene.size(), CV_8U);
  cv::warpPerspective(query, warped, m, scene.size(), cv::INTER_LINEAR);
  const cv::Mat warped_band = Band(warped);
  cv::fillConvexPoly(region, outline, 255);
  cv::erode(region, region, cv::Mat::ones(9, 9, CV_8U));
  const auto outer =
      cv::boundingRect(outline) & cv::Rect(0, 0, scene.cols, scene.rows);
  const auto middle =
      (corners[0] + corners[1] + corners[2] + corners[3]) * .25f;
  struct Acc {
    double dot = 0, x2 = 0, y2 = 0;
    double corr() const { return dot / std::sqrt(std::max(1.0, x2 * y2)); }
  };
  Acc total;
  std::array<Acc, 4> tiles{};
  for (int y = outer.y; y < outer.br().y; y += 2) {
    for (int x = outer.x; x < outer.br().x; x += 2) {
      if (!region.at<uchar>(y, x))
        continue;
      const double q = warped_band.at<float>(y, x),
                   s = scene_band.at<float>(y, x);
      auto &t = tiles[(y > middle.y ? 2 : 0) + (x > middle.x ? 1 : 0)];
      t.dot += q * s;
      t.x2 += q * q;
      t.y2 += s * s;
    }
  }
  int agree = 0;
  for (const auto &t : tiles) {
    total.dot += t.dot;
    total.x2 += t.x2;
    total.y2 += t.y2;
    if (t.corr() > .16)
      agree++;
  }
  if (agree < 3 || total.corr() < .245)
    return {};
  std::sort(errors.begin(), errors.end());
  return {corners, static_cast<int>(qa.size()), total.corr(),
          errors[errors.size() / 2]};
}

Fit MatchScale(const cv::Mat &query, const cv::Mat &scene,
               const cv::Mat &scene_band, const Features &q,
               const Features &target, cv::FlannBasedMatcher &index) {
  std::vector<std::vector<cv::DMatch>> pairs;
  index.knnMatch(q.descriptors, pairs, 2);
  std::vector<cv::DMatch> accepted;
  for (const auto &pair : pairs) {
    if (pair.size() == 2 && pair[0].distance < .77 * pair[1].distance)
      accepted.push_back(pair[0]);
  }
  std::sort(accepted.begin(), accepted.end(), [](const auto &x, const auto &y) {
    return x.distance < y.distance;
  });
  std::set<std::pair<int, int>> source_keys, dest_keys;
  std::vector<Point> a, b;
  for (const auto &d : accepted) {
    const auto src = q.keys[d.queryIdx].pt, dst = target.keys[d.trainIdx].pt;
    const auto u = Cell(src), v = Cell(dst);
    if (source_keys.count(u) || dest_keys.count(v))
      continue;
    a.push_back(src);
    b.push_back(dst);
    source_keys.insert(u);
    dest_keys.insert(v);
  }
  auto fit = Check(query, scene, scene_band, a, b);
  return fit;
}

Fit Locate(const cv::Mat &query, const cv::Mat &scene) {
  const auto target =
      Describe(scene, std::min(1.7, 2460.0 / std::max(scene.cols, scene.rows)));
  if (target.descriptors.rows < 12)
    return {};
  const cv::Mat scene_band = Band(scene);
  cv::FlannBasedMatcher index;
  index.add(std::vector<cv::Mat>{target.descriptors});
  index.train();
  std::vector<Fit> fits;
  std::vector<Features> query_scales;
  for (const double factor : {.17, .25, .34, .43, .57, .76, 1.0}) {
    const double scale =
        factor * std::min(1.25, 1500.0 / std::max(query.cols, query.rows));
    if (std::min(query.cols, query.rows) * scale < 40)
      continue;
    auto q = Describe(query, scale);
    if (q.descriptors.rows < 12)
      continue;
    auto fit = MatchScale(query, scene, scene_band, q, target, index);
    if (fit.matches > 0)
      fits.push_back(std::move(fit));
    query_scales.push_back(std::move(q));
  }
  if (fits.empty())
    return {};
  std::sort(fits.begin(), fits.end(),
            [](const Fit &a, const Fit &b) { return a.score() > b.score(); });
  if (fits.size() == 1 &&
      (fits.front().matches < 12 || fits.front().correlation < .35))
    return {};
  const auto &best = fits.front();
  const double span = std::sqrt(cv::contourArea(best.corners));
  int agreeing = 0;
  const auto centre = [](const std::vector<Point> &p) {
    return (p[0] + p[1] + p[2] + p[3]) * .25f;
  };
  for (const auto &fit : fits) {
    const auto offset = cv::norm(centre(fit.corners) - centre(best.corners));
    if (offset > span * .23 && fit.score() > best.score() * .80)
      return {};
    double max_edge = 0;
    for (int i = 0; i < 4; i++) {
      max_edge = std::max(max_edge, cv::norm(fit.corners[i] - best.corners[i]));
    }
    if (offset < span * .065 && max_edge < std::max(12.0, span * .19))
      agreeing++;
  }
  if (agreeing < 2 && (best.matches < 12 || best.correlation < .35))
    return {};
  // Parallel pump trains and duplicated skids can carry the very same
  // drawing. Search the rest of the sheet again without the first copy;
  // reject the registration if the detail fits a second location.
  Features remaining;
  for (int i = 0; i < target.descriptors.rows; i++) {
    if (cv::pointPolygonTest(best.corners, target.keys[i].pt, true) >= -6)
      continue;
    remaining.keys.push_back(target.keys[i]);
    remaining.descriptors.push_back(target.descriptors.row(i));
  }
  if (remaining.descriptors.rows >= 12) {
    cv::FlannBasedMatcher alternatives;
    alternatives.add(std::vector<cv::Mat>{remaining.descriptors});
    alternatives.train();
    for (const auto &q : query_scales) {
      const auto alternative =
          MatchScale(query, scene, scene_band, q, remaining, alternatives);
      if (alternative.matches >= 7 &&
          alternative.correlation >= std::max(.26, best.correlation * .80) &&
          cv::norm(centre(alternative.corners) - centre(best.corners)) >
              span * .22)
        return {};
    }
  }
  return best;
}
} // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  try {
    std::array<uint32_t, 5> dims{};
    if (!ReadAll(dims.data(), sizeof(dims))) return 2;
    if (dims[0] == 0x31504d50) {
      if (dims[1] < 36 || dims[2] < 36 || dims[1] > 1024 || dims[2] > 1024 || dims[3] || dims[4]) return 2;
      cv::Mat page(dims[2], dims[1], CV_8U);
      if (!ReadAll(page.data, page.total())) return 2;
      cv::setNumThreads(2);
      Output(ReadInlinePumps(page));
      return 0;
    }
    if (dims[0] != 0x31444950)
      return 2;
    for (size_t i = 1; i < dims.size(); i++) {
      if (dims[i] < 40 || dims[i] > 1800)
        return 2;
    }
    cv::Mat query(dims[2], dims[1], CV_8U), scene(dims[4], dims[3], CV_8U);
    if (!ReadAll(query.data, query.total()) ||
        !ReadAll(scene.data, scene.total()))
      return 2;
    cv::setNumThreads(4);
    const auto fit = Locate(query, scene);
    std::ostringstream out;
    out << std::setprecision(10) << "{\"corners\":[";
    for (size_t i = 0; i < fit.corners.size(); i++) {
      if (i)
        out << ",";
      out << "[" << fit.corners[i].x / (scene.cols - 1) << ","
          << fit.corners[i].y / (scene.rows - 1) << "]";
    }
    out << "],\"matches\":" << fit.matches
        << ",\"correlation\":" << fit.correlation
        << ",\"errorPixels\":" << fit.error << "}";
    Output(out.str());
    return 0;
  } catch (const cv::Exception &) {
    return 3;
  } catch (const std::exception &) {
    return 3;
  }
}
