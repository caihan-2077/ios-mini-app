import SwiftUI

struct SplashView: View {
    var body: some View {
        GeometryReader { geo in
            Image("Splash")
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .background(Color.black)
        }
        .ignoresSafeArea()
        .background(Color.black)
    }
}

#Preview {
    SplashView()
}
