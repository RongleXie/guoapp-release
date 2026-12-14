# state-management

播放器状态归 PlaybackSession。偏好沿用 shared_preferences，核心状态经 repository.initialize 加载。避免在 build 中重复初始化。
