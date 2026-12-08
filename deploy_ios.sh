# Put a .env in ios/fastlane with relevant variables described in README.md
cd ios
xcodegen generate
bundle exec fastlane beta_local
