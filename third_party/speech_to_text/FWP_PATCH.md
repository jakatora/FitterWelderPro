This is speech_to_text 7.5.0 under its accompanying LICENSE.

Android stop/cancel replies now occur inside the posted main-thread action,
after calling SpeechRecognizer, and synchronous exceptions are returned to
Dart. A returned success only confirms that the platform method was invoked;
it does not independently prove the system service released the microphone.
Recheck this patch when upgrading the upstream plugin.
