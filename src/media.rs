//! Клавиши воспроизведения, наушники и Пункт управления macOS.

#[derive(Clone, Copy, Debug)]
pub enum Command {
    Toggle,
    Play,
    Pause,
    Next,
    Previous,
    Seek(f64),
}

#[cfg(target_os = "macos")]
mod system {
    use super::Command;
    use block2::RcBlock;
    use objc2::runtime::AnyObject;
    use objc2_foundation::{NSDictionary, NSNumber, NSString};
    use objc2_media_player::*;
    use std::ptr::NonNull;
    use std::rc::Rc;

    pub fn listen(send: impl Fn(Command) + 'static) {
        let send = Rc::new(send);
        let on = |target: &MPRemoteCommand, command: Command| {
            let send = send.clone();
            let block = RcBlock::new(move |_: NonNull<MPRemoteCommandEvent>| {
                send(command);
                MPRemoteCommandHandlerStatus::Success
            });
            // система хранит обработчик, пока приложение работает
            unsafe { target.addTargetWithHandler(&block) };
        };
        unsafe {
            let center = MPRemoteCommandCenter::sharedCommandCenter();
            on(&center.togglePlayPauseCommand(), Command::Toggle);
            on(&center.playCommand(), Command::Play);
            on(&center.pauseCommand(), Command::Pause);
            on(&center.nextTrackCommand(), Command::Next);
            on(&center.previousTrackCommand(), Command::Previous);

            let send = send.clone();
            let block = RcBlock::new(move |event: NonNull<MPRemoteCommandEvent>| {
                let event = event.as_ref();
                match event.downcast_ref::<MPChangePlaybackPositionCommandEvent>() {
                    Some(e) => {
                        send(Command::Seek(e.positionTime()));
                        MPRemoteCommandHandlerStatus::Success
                    }
                    None => MPRemoteCommandHandlerStatus::CommandFailed,
                }
            });
            center
                .changePlaybackPositionCommand()
                .addTargetWithHandler(&block);
        }
    }

    pub fn show(track: Option<(&str, f64, f64, bool)>) {
        unsafe {
            let center = MPNowPlayingInfoCenter::defaultCenter();
            let Some((title, duration, position, playing)) = track else {
                center.setNowPlayingInfo(None);
                center.setPlaybackState(MPNowPlayingPlaybackState::Stopped);
                return;
            };
            let title = NSString::from_str(title);
            let numbers = [duration, position, if playing { 1.0 } else { 0.0 }]
                .map(NSNumber::new_f64);
            let title: &AnyObject = &title;
            let info = NSDictionary::from_slices(
                &[
                    MPMediaItemPropertyTitle,
                    MPMediaItemPropertyPlaybackDuration,
                    MPNowPlayingInfoPropertyElapsedPlaybackTime,
                    MPNowPlayingInfoPropertyPlaybackRate,
                ],
                &[title, &numbers[0], &numbers[1], &numbers[2]],
            );
            center.setNowPlayingInfo(Some(&info));
            center.setPlaybackState(if playing {
                MPNowPlayingPlaybackState::Playing
            } else {
                MPNowPlayingPlaybackState::Paused
            });
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod system {
    pub fn listen(_: impl Fn(super::Command) + 'static) {}
    pub fn show(_: Option<(&str, f64, f64, bool)>) {}
}

pub use system::{listen, show};
