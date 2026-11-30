#include "inline_pumps.hpp"
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <sstream>
#include <vector>

namespace {
struct Mark {
  cv::Point center;
  double radius, score;
  int rotation;
  cv::Rect plate;
};
const cv::Point directions[] = {{1,0},{0,-1},{-1,0},{0,1}};

cv::Mat StrokeContrast(const cv::Mat &image) {
  cv::Mat pixels, blurred;
  image.convertTo(pixels, CV_32F);
  cv::GaussianBlur(pixels, blurred, {}, 2);
  return blurred - pixels;
}

cv::Mat PumpGlyph(double radius) {
  const int span = static_cast<int>(std::ceil(radius*1.9)), width = 2*span+1;
  cv::Mat raw(width*4,width*4,CV_8U,cv::Scalar(220)), small;
  const cv::Point center(4*span+2,4*span+2);
  const int r=cvRound(4*radius), t=std::max(3,cvRound(radius*.46));
  cv::circle(raw,center,r,40,t,cv::LINE_AA);
  for (int sign : {-1,1}) {
    cv::line(raw,center+cv::Point(0,r*sign),center+cv::Point(r,0),40,t,cv::LINE_AA);
    cv::line(raw,center+cv::Point(r*sign,0),center+cv::Point(sign*(r+4*cvRound(.75*radius)),0),55,t,cv::LINE_AA);
  }
  cv::resize(raw,small,cv::Size(width,width),0,0,cv::INTER_AREA);
  return StrokeContrast(small);
}

// Use all four borders and require ink inside the plate. This rejects empty
// rectangles and line crossings adjacent to a weak circular symbol.
cv::Rect NearbyPlate(const cv::Mat &gray, const Mark &m) {
  double best=25;
  cv::Rect plate;
  for (auto side: directions) {
    const cv::Point probe=m.center+cv::Point(static_cast<int>(side.x*m.radius*2.25),static_cast<int>(side.y*m.radius*2.25));
    const int n=static_cast<int>(std::ceil(m.radius*1.8));
    for(double wscale : {1.6,2.,2.35}) for(double hscale : {.9,1.2,1.45}) for(int flip : {0,1}) {
      const int w=cvRound((flip?hscale:wscale)*m.radius), h=cvRound((flip?wscale:hscale)*m.radius);
      if(std::min(w,h)<4)continue;
      for(int top=std::max(2,probe.y-n+2);top+h+2<=std::min(gray.rows-1,probe.y+n);++top) {
        for(int left=std::max(2,probe.x-n+2);left+w+2<=std::min(gray.cols-1,probe.x+n);++left) {
          if(cv::norm(cv::Point(left+w/2,top+h/2)-m.center)<m.radius*1.32)continue;
          std::array<double,4> e{};
          for(int x=left+1;x<left+w-1;++x) {
            e[0]+=gray.at<uchar>(top-2,x)-gray.at<uchar>(top,x);
            e[1]+=gray.at<uchar>(top+h+2,x)-gray.at<uchar>(top+h,x);
          }
          for(int y=top+1;y<top+h-1;++y) {
            e[2]+=gray.at<uchar>(y,left-2)-gray.at<uchar>(y,left);
            e[3]+=gray.at<uchar>(y,left+w+2)-gray.at<uchar>(y,left+w);
          }
          e[0]/=(w-2); e[1]/=(w-2); e[2]/=(h-2); e[3]/=(h-2);
          std::sort(e.begin(),e.end());
          const double score=(.35*e[0]+.65*e[1]+e[2]+.45*e[3])/2.45;
          if(score<=best || (w-3)*(h-3)<4)continue;
          double lo,hi;
          cv::minMaxLoc(gray(cv::Rect(left+2,top+2,w-3,h-3)),&lo,&hi);
          if(hi-lo>=36) {best=score; plate={left,top,w+1,h+1};}
        }
      }
    }
  }
  return plate;
}

bool HousingAndPorts(const cv::Mat &gray,const Mark &m) {
  const double r=m.radius;
  const auto u=directions[m.rotation];
  const cv::Point n(-u.y,u.x);
  if(std::min({m.center.x,m.center.y,gray.cols-m.center.x,gray.rows-m.center.y}) < 3*r)return false;
  auto sample=[&](double a,double b) -> double {
    return gray.at<uchar>(cvRound(m.center.y+u.y*a+n.y*b),cvRound(m.center.x+u.x*a+n.x*b));
  };
  auto ridge=[&](double a,double b,double va,double vb,double gap) {
    const double center=std::min({sample(a-.55*va,b-.55*vb),sample(a,b),sample(a+.55*va,b+.55*vb)});
    return std::min(sample(a+gap*va,b+gap*vb),sample(a-gap*va,b-gap*vb))-center;
  };
  std::array<double,24> ring{};
  int hits=0;
  for(size_t i=0;i<ring.size();i++) {
    const double t=2*CV_PI*i/ring.size(), x=std::cos(t), y=std::sin(t);
    ring[i]=ridge(r*x,r*y,x,y,std::max(1.65,r*.30));
    if(ring[i]>12)++hits;
  }
  std::sort(ring.begin(),ring.end());
  if(hits<18 || (ring[11]+ring[12])/2<=26)return false;
  double asymmetry=0, core=0, squares=0;
  hits=0;
  for(int sign : {-1,1}) {
    for(double f : {.22,.37,.53,.68,.80}) {
      const double arm=ridge(r*(1-f),r*f*sign,.707,.707*sign,std::max(1.65,r*.31));
      asymmetry+=arm-ridge(-r*(1-f),r*f*sign,-.707,.707*sign,std::max(1.65,r*.31));
      if(arm>10)++hits;
    }
    int ports=0, count=0;
    for(int k=2;k<cvRound(r*1.2)+3;++k) {
      ++count;
      if(ridge(sign*(r+k),0,0,1,2.5)>10)++ports;
    }
    if(ports<count*.33)return false;
    for(double f : {.12,.28,.45}) {
      const double v=sample(-r*f,sign*r*.18);
      core+=v; squares+=v*v;
    }
  }
  const bool clearChevron = hits >= 4 && asymmetry > 350;
  const bool faintChevron = m.score < .49 && ring[3] > 12 && ring[11]+ring[12] > 100 &&
                            hits >= 2 && asymmetry > 280;
  return (clearChevron || faintChevron) && squares/6-core*core/36<18*18;
}
} // namespace

std::string ReadInlinePumps(const cv::Mat &gray) {
  cv::Mat bands=StrokeContrast(gray), best(gray.size(),CV_32F,cv::Scalar(0)),
          radii=best.clone(), angles(gray.size(),CV_8U,cv::Scalar(0));
  for(double r : {4.5,5.5,6.5,7.5,8.5,10.,12.}) {
    cv::Mat glyph=PumpGlyph(r);
    if(glyph.rows>=gray.rows || glyph.cols>=gray.cols)continue;
    for(int rot=0;rot<4;++rot) {
      cv::Mat score,update;
      cv::matchTemplate(bands,glyph,score,cv::TM_CCOEFF_NORMED);
      const cv::Rect area(glyph.cols/2,glyph.rows/2,score.cols,score.rows);
      cv::compare(score,best(area),update,cv::CMP_GT);
      score.copyTo(best(area),update);
      radii(area).setTo(r,update);
      angles(area).setTo(rot,update);
      cv::rotate(glyph,glyph,cv::ROTATE_90_COUNTERCLOCKWISE);
    }
  }
  cv::Mat peaks; cv::dilate(best,peaks,cv::Mat::ones(7,7,CV_8U));
  std::vector<Mark> marks;
  for(int y=0;y<gray.rows;++y)for(int x=0;x<gray.cols;++x) {
    const double score=best.at<float>(y,x);
    if(score<.335 || score!=peaks.at<float>(y,x))continue;
    Mark mark{{x,y},radii.at<float>(y,x),score,angles.at<uchar>(y,x),{}};
    if(!HousingAndPorts(gray,mark))continue;
    mark.plate=NearbyPlate(gray,mark);
    if(score>=.49 || !mark.plate.empty())marks.push_back(mark);
  }
  std::sort(marks.begin(),marks.end(),[](const Mark &a,const Mark &b){return a.score>b.score;});
  std::ostringstream out;
  out<<"[";
  std::vector<Mark> kept;
  for(const auto &m:marks) {
    if(std::any_of(kept.begin(),kept.end(),[&](const Mark &p){return cv::norm(p.center-m.center)<std::max(p.radius,m.radius)*2;}))continue;
    if(m.score<.49 && std::none_of(kept.begin(),kept.end(),[&](const Mark &p){return p.score>=.49 && std::abs(p.radius-m.radius)<=p.radius*.22;}))continue;
    if(!kept.empty())out<<",";
    out<<"["<<m.center.x<<","<<m.center.y<<","<<m.radius<<","<<m.rotation<<","<<m.plate.x<<","<<m.plate.y<<","<<m.plate.width<<","<<m.plate.height<<"]";
    kept.push_back(m);
  }
  out<<"]";return out.str();
}
