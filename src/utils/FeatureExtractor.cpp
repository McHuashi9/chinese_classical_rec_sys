#include "utils/FeatureExtractor.h"
#include "utils/Logger.h"

std::array<double, kNumDims> FeatureExtractor::getNormalizedFeatures(const Text& text) {
    LOG_DEBUG("提取特征: 文章ID={}", text.getId());
    
    // 论文 Table 3: 10 维标准化特征映射
    // 注意：特征已在 Python 预处理阶段标准化到 [0,1]
    std::array<double, kNumDims> features{};
    for (int i = 0; i < kNumDims; i++) {
        features[i] = text.getDifficulty(i);
    }
    return features;
}
