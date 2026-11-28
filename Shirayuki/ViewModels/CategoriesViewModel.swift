import Foundation
import Combine

/// Loads and publishes categories available for comic browsing.
@MainActor
final class CategoriesViewModel: ObservableViewModel {
    @Published var categories: [PicaCategory] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    func loadCategories() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        #if DEBUG
        if HomeUITestFixtures.isEnabled {
            await HomeUITestFixtures.ensureImagesSeeded()
            categories = HomeUITestFixtures.categories
            return
        }
        #endif

        do {
            categories = try await PicaAPIService.shared.fetchCategories()
        } catch {
            handleError(error)
        }
    }
}
