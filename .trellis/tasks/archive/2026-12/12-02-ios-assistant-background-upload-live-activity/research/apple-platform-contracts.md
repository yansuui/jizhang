# Apple platform research — background assistant image upload and Live Activity

Research date: 2026-12-02. This note records platform constraints used by the plan; it is not device-test evidence.

## Background URLSession

- Use a stable, unique background session identifier and recreate the session with the same identifier when the app launches or receives background-session events. The system can continue transfers outside the app process and relaunch the app to deliver events.
- Background sessions require delegate-based handling for completion/relaunch events. `UIApplicationDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)` supplies a completion handler; retain it until `urlSessionDidFinishEvents(forBackgroundURLSession:)`, then invoke on the main queue.
- Background uploads must be file-backed with `uploadTask(with:fromFile:)`. Do not rely on `URLRequest.httpBody` or `httpBodyStream`; they are ignored for this background upload path. The file's contents become the HTTP request body; a JSON request can therefore remain the existing wire contract by writing the complete JSON bytes to a protected temporary file and setting the existing JSON content type.
- The system may call upload progress delegates when it delivers events, but does not promise frequent app wakeups while suspended. Progress shown in a Live Activity is best-effort; stage state is more reliable than a real-time percentage.
- A user force-quit cancels background transfers and prevents automatic relaunch. Do not claim that a transfer completes after force-quit. If the user later opens the app, reconcile or explicitly retry the same request identity.
- Server/network success and physical-device behavior still need to be tested separately; these platform APIs do not establish app-specific correctness.

## ActivityKit and Dynamic Island

- Add an `ActivityConfiguration` to the existing WidgetKit extension, declare `NSSupportsLiveActivities = YES` in the containing app Info.plist, and share the `ActivityAttributes` contract between app and extension.
- Starting a local Live Activity requires the app to be foregrounded. The user/system may disable Live Activities; check `ActivityAuthorizationInfo.areActivitiesEnabled` and allow the transfer to continue without an activity.
- ActivityKit activities can be updated/ended from the app while background execution is available; a server-driven update while the app is suspended would require ActivityKit push updates and APNs, which is deliberately out of scope.
- A Live Activity can be active for up to 8 hours; after ending, the Lock Screen presentation can remain for up to 4 more hours unless dismissed. Users can dismiss activities. Dynamic Island is available only on supported iPhone hardware; other supported iOS devices may show Lock Screen Live Activities only.
- Keep the Activity attributes/content generic. Never put image bytes, bill amounts, merchant, notes, account identifiers, API credentials or request secrets into Activity content.

## Official Apple references

- [Downloading files in the background](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)
- [URLSessionConfiguration.background(withIdentifier:)](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/background(withidentifier:))
- [URLSessionUploadTask upload from file](https://developer.apple.com/documentation/foundation/urlsessionuploadtask/uploadtask(with:fromfile:))
- [URLSession upload progress delegate](https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:didsendbodydata:totalbytessent:totalbytesexpectedtosend:))
- [UIApplicationDelegate background URLSession event callback](https://developer.apple.com/documentation/uikit/uiapplicationdelegate/application(_:handleeventsforbackgroundurlsession:completionhandler:))
- [Displaying live data with Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
- [ActivityConfiguration](https://developer.apple.com/documentation/widgetkit/activityconfiguration)
- [NSSupportsLiveActivities](https://developer.apple.com/documentation/bundleresources/information-property-list/nssupportsliveactivities)
- [ActivityAuthorizationInfo](https://developer.apple.com/documentation/activitykit/activityauthorizationinfo)
- [ActivityState.dismissed](https://developer.apple.com/documentation/activitykit/activitystate/dismissed)
- [Starting and updating Live Activities with ActivityKit push notifications](https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications)
- [iPhone 14 Pro and iPhone 14 Pro Max introduce Dynamic Island](https://www.apple.com/newsroom/2022/09/apple-debuts-iphone-14-pro-and-iphone-14-pro-max/)

## Implementation-time correction: background redirects

Apple explicitly says `willPerformHTTPRedirection` is called **only** for default/ephemeral tasks; background tasks automatically follow redirects. The original plan's promise to carry the ephemeral redirect rejection into background URLSession was incorrect. A final-origin check happens after transmission and cannot prevent a foreign send. HTTPS protection-space host/port allowlisting can cancel a delivered trust challenge while leaving ATS/default certificate validation intact, but Apple does not document that this application callback is always available before a redirect when the process is absent. Therefore this is defense in depth, not strict background redirect prevention. The existing endpoint/proxy must respond directly. No server/API/proxy change is authorized or made by this task. Do not treat URLProtocol tests (which inject an ephemeral configuration) as proof about daemon redirects or suspended process behavior.

- [Redirect delegate contract](https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:willperformhttpredirection:newrequest:completionhandler:))
- [Manual server trust and hostname checks](https://developer.apple.com/documentation/foundation/performing-manual-server-trust-authentication)
- [Session authentication challenge](https://developer.apple.com/documentation/foundation/urlsessiondelegate/urlsession(_:didreceive:completionhandler:))

## Deferred

This MVP uses only local ActivityKit updates, not ActivityKit push notifications. Consequently it cannot promise continuously refreshed progress while the process is suspended. The iOS 17 deployment target includes ActivityKit and local Live Activities; remote-start version support and frequent APNs update keys are not required by this scope and are not used.
